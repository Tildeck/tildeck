package main

import (
	"context"
	"sync"

	"github.com/golang-sql/sqlexp"
)

type endOfMessages struct{}

type messages struct {
	mutex   sync.Mutex
	change  *sync.Cond
	waiting []sqlexp.RawMessage
}

func collect(ctx context.Context, incoming *sqlexp.ReturnMessage) *messages {
	m := &messages{}
	m.change = sync.NewCond(&m.mutex)
	go func() {
		for {
			message := incoming.Message(ctx)
			m.mutex.Lock()
			m.waiting = append(m.waiting, message)
			isOver := ctx.Err() != nil
			if isOver {
				m.waiting = append(m.waiting, endOfMessages{})
			}
			m.mutex.Unlock()
			m.change.Signal()
			if isOver {
				return
			}
		}
	}()
	return m
}

func (m *messages) next() sqlexp.RawMessage {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	for len(m.waiting) == 0 {
		m.change.Wait()
	}
	message := m.waiting[0]
	m.waiting = m.waiting[1:]
	return message
}
