package main

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"sync"

	"github.com/golang-sql/sqlexp"
	mssql "github.com/microsoft/go-mssqldb"
	"github.com/microsoft/go-mssqldb/msdsn"
)

type eventKind int32

const (
	eventSend eventKind = iota
	eventOpened
	eventRefused
	eventColumns
	eventRow
	eventRowCount
	eventEndOfRows
	eventAffected
	eventMessage
	eventStopped
	eventFinished
	eventClosed
)

var errUnreadable = errors.New("the sign-in could not be read")

type limits struct {
	rows        int64
	messages    int
	bytes       int
	bytesInCell int
}

func (l *limits) allowMessage() bool {
	l.messages--
	return l.messages >= 0
}

type session struct {
	wire *wire

	telling sync.Mutex
	event   func(eventKind, []byte)

	mutex  sync.Mutex
	db     *sql.DB
	conn   *sql.Conn
	cancel context.CancelFunc
	closed bool
}

func newSession(event func(eventKind, []byte)) *session {
	s := &session{event: event, cancel: func() {}}
	s.wire = newWire(func(data []byte) { s.tell(eventSend, data) })
	return s
}

func (s *session) tell(kind eventKind, data []byte) {
	s.telling.Lock()
	defer s.telling.Unlock()
	if s.event == nil {
		return
	}
	s.event(kind, data)
	if kind == eventClosed {
		s.event = nil
	}
}

func (s *session) tellAs(kind eventKind, value any) {
	data, err := json.Marshal(value)
	if err != nil {
		panic(err)
	}
	s.tell(kind, data)
}

type signIn struct {
	Username string `json:"username"`
	Password string `json:"password"`
	Database string `json:"database"`
}

func (s *session) open(asked []byte) {
	err := s.connect(asked)
	if err == nil {
		s.tell(eventOpened, nil)
		return
	}
	var refusal mssql.Error
	refused := errors.As(err, &refusal)
	text := err.Error()
	if refused {
		text = strings.TrimPrefix(refusal.Message, "login error: ")
	}
	s.tellAs(eventRefused, map[string]any{"byServer": refused, "text": text})
}

func (s *session) connect(asked []byte) (err error) {
	defer func() {
		if problem := recover(); problem != nil {
			err = fmt.Errorf("%v", problem)
		}
	}()
	var with signIn
	if json.Unmarshal(asked, &with) != nil {
		return errUnreadable
	}
	if with.Username == "" {
		return errors.New("a username is required")
	}
	address := url.URL{
		Scheme: "sqlserver",
		User:   url.UserPassword(with.Username, with.Password),
		Host:   "localhost",
		RawQuery: url.Values{
			"database":       {with.Database},
			"app name":       {"Tildeck"},
			"workstation id": {"Tildeck"},
			"encrypt":        {"disable"},
			"disableretry":   {"true"},
			"protocol":       {"tcp"},
		}.Encode(),
	}
	config, err := msdsn.Parse(address.String())
	if err != nil {
		return errUnreadable
	}
	connector := mssql.NewConnectorConfig(config)
	connector.Dialer = s.wire
	db := sql.OpenDB(connector)
	conn, err := db.Conn(context.Background())
	s.mutex.Lock()
	defer s.mutex.Unlock()
	s.db, s.conn = db, conn
	if s.closed {
		s.disconnect()
	}
	return err
}

func (s *session) disconnect() {
	db, conn := s.db, s.conn
	s.db, s.conn = nil, nil
	go func() {
		if conn != nil {
			conn.Close()
		}
		if db != nil {
			db.Close()
		}
	}()
}

func (s *session) start(text string, limits *limits) {
	s.mutex.Lock()
	conn := s.conn
	ctx, cancel := context.WithCancel(context.Background())
	s.cancel = cancel
	s.mutex.Unlock()
	if conn == nil {
		cancel()
		s.tell(eventFinished, []byte{0})
		return
	}
	go func() {
		defer cancel()
		s.run(ctx, conn, text, limits)
		usable := byte(0)
		if !s.wire.hasEnded() && isUsable(conn) {
			usable = 1
			if ctx.Err() != nil {
				s.tell(eventStopped, nil)
			}
		}
		s.tell(eventFinished, []byte{usable})
	}()
}

func isUsable(conn *sql.Conn) bool {
	usable := false
	err := conn.Raw(func(connection any) error {
		usable = connection.(driver.Validator).IsValid()
		return nil
	})
	return err == nil && usable
}

func (s *session) stop() {
	s.mutex.Lock()
	defer s.mutex.Unlock()
	s.cancel()
}

func (s *session) close() {
	s.mutex.Lock()
	s.closed = true
	s.cancel()
	s.wire.Close()
	s.disconnect()
	s.mutex.Unlock()
	s.tell(eventClosed, nil)
}

func (s *session) run(ctx context.Context, conn *sql.Conn, text string, limits *limits) {
	told := false
	tellError := func(err error) {
		if !told || limits.allowMessage() {
			s.tellAs(eventMessage, map[string]any{"isError": true, "text": textOf(err)})
		}
		told = true
	}
	defer func() {
		if problem := recover(); problem != nil {
			tellError(fmt.Errorf("%v", problem))
		}
	}()
	err := s.tellResults(ctx, conn, text, limits, tellError)
	if err != nil && ctx.Err() == nil && !told && !s.wire.hasEnded() {
		tellError(err)
	}
}

func (s *session) tellResults(
	ctx context.Context, conn *sql.Conn, text string, limits *limits, tellError func(error),
) error {
	incoming := &sqlexp.ReturnMessage{}
	rows, err := conn.QueryContext(ctx, text, incoming)
	if err != nil {
		return err
	}
	defer rows.Close()
	go func() {
		select {
		case <-s.wire.readToEnd:
			_ = sqlexp.ReturnMessageEnqueue(ctx, incoming, endOfMessages{})
		case <-ctx.Done():
		}
	}()
	messages := collect(ctx, incoming)
	afterRows := false
	for {
		switch message := messages.next().(type) {
		case endOfMessages:
			return nil
		case sqlexp.MsgNotice:
			if limits.allowMessage() {
				s.tellAs(eventMessage, map[string]any{"isError": false, "text": message.Message.String()})
			}
		case sqlexp.MsgError:
			tellError(message.Error)
		case sqlexp.MsgRowsAffected:
			if !afterRows && limits.allowMessage() {
				s.tellAs(eventAffected, message.Count)
			}
		case sqlexp.MsgNextResultSet:
			afterRows = false
			if !rows.NextResultSet() {
				return rows.Err()
			}
		case sqlexp.MsgNext:
			afterRows = true
			if err := s.tellRows(rows, limits); err != nil {
				return err
			}
		}
	}
}

const rowsBetweenCounts = 1000

func (s *session) tellRows(rows *sql.Rows, limits *limits) error {
	types, err := rows.ColumnTypes()
	if err != nil {
		return err
	}
	columns := make([]column, len(types))
	for i, kind := range types {
		columns[i] = columnOf(kind)
	}
	s.tellAs(eventColumns, columns)
	values := make([]any, len(types))
	places := make([]any, len(types))
	for i := range values {
		places[i] = &values[i]
	}
	total := int64(0)
	for ; rows.Next(); total++ {
		if total >= limits.rows || limits.bytes <= 0 {
			if total%rowsBetweenCounts == 0 {
				s.tellAs(eventRowCount, total)
			}
			continue
		}
		if err := rows.Scan(places...); err != nil {
			return err
		}
		s.tell(eventRow, encodeRow(columns, values, limits))
	}
	s.tellAs(eventEndOfRows, total)
	return nil
}

func textOf(err error) string {
	var told mssql.Error
	if !errors.As(err, &told) {
		return err.Error()
	}
	place := fmt.Sprintf("Msg %d, Level %d, State %d", told.Number, told.Class, told.State)
	if told.ProcName != "" {
		place += ", Procedure " + told.ProcName
	}
	return fmt.Sprintf("%s, Line %d\n%s", place, told.LineNo, told.Message)
}
