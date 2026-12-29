package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"sync"
	"time"
)

type wire struct {
	send          func([]byte)
	mutex         sync.Mutex
	change        *sync.Cond
	unread        bytes.Buffer
	ended         bool
	dialed        bool
	readToEnd     chan struct{}
	readToEndOnce sync.Once
}

func newWire(send func([]byte)) *wire {
	w := &wire{send: send, readToEnd: make(chan struct{})}
	w.change = sync.NewCond(&w.mutex)
	return w
}

func (w *wire) receive(data []byte) {
	w.mutex.Lock()
	defer w.mutex.Unlock()
	if len(data) == 0 {
		w.ended = true
	} else if !w.ended {
		w.unread.Write(data)
	}
	w.change.Broadcast()
}

func (w *wire) hasEnded() bool {
	w.mutex.Lock()
	defer w.mutex.Unlock()
	return w.ended
}

func (w *wire) HostName() string { return "" }

func (w *wire) DialContext(context.Context, string, string) (net.Conn, error) {
	w.mutex.Lock()
	defer w.mutex.Unlock()
	if w.dialed {
		return nil, errors.New("the server asked to connect to another server")
	}
	w.dialed = true
	return w, nil
}

func (w *wire) Read(into []byte) (int, error) {
	w.mutex.Lock()
	defer w.mutex.Unlock()
	for w.unread.Len() == 0 {
		if w.ended {
			w.readToEndOnce.Do(func() { close(w.readToEnd) })
			return 0, io.EOF
		}
		w.change.Wait()
	}
	return w.unread.Read(into)
}

func (w *wire) Write(data []byte) (int, error) {
	if w.hasEnded() {
		return 0, net.ErrClosed
	}
	w.send(data)
	return len(data), nil
}

func (w *wire) Close() error {
	w.receive(nil)
	return nil
}

func (w *wire) LocalAddr() net.Addr              { return &net.TCPAddr{} }
func (w *wire) RemoteAddr() net.Addr             { return &net.TCPAddr{} }
func (w *wire) SetDeadline(time.Time) error      { return nil }
func (w *wire) SetReadDeadline(time.Time) error  { return nil }
func (w *wire) SetWriteDeadline(time.Time) error { return nil }
