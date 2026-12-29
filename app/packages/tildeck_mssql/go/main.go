package main

/*
#include <stdint.h>
#include <stdlib.h>

typedef void (*tildeck_event)(int32_t kind, uint8_t *data, int64_t length);

static inline void tildeck_tell(tildeck_event event, int32_t kind, void *data, int64_t length) {
	event(kind, (uint8_t *)data, length);
}
*/
import "C"

import (
	"sync"
	"sync/atomic"
	"unsafe"
)

var (
	sessions sync.Map
	lastID   atomic.Int64
)

func sessionOf(id C.int64_t) *session {
	found, ok := sessions.Load(int64(id))
	if !ok {
		return nil
	}
	return found.(*session)
}

//export TildeckMssqlOpen
func TildeckMssqlOpen(event C.tildeck_event, asked unsafe.Pointer, length C.int32_t) C.int64_t {
	id := lastID.Add(1)
	s := newSession(func(kind eventKind, data []byte) {
		C.tildeck_tell(event, C.int32_t(kind), C.CBytes(data), C.int64_t(len(data)))
	})
	sessions.Store(id, s)
	go s.open(C.GoBytes(asked, length))
	return C.int64_t(id)
}

//export TildeckMssqlReceive
func TildeckMssqlReceive(id C.int64_t, data unsafe.Pointer, length C.int32_t) {
	if s := sessionOf(id); s != nil {
		s.wire.receive(C.GoBytes(data, length))
	}
}

//export TildeckMssqlRun
func TildeckMssqlRun(id C.int64_t, sql unsafe.Pointer, length C.int32_t, rows, messages, bytes, bytesInCell C.int64_t) {
	if s := sessionOf(id); s != nil {
		s.start(string(C.GoBytes(sql, length)), &limits{
			rows: int64(rows), messages: int(messages), bytes: int(bytes), bytesInCell: int(bytesInCell),
		})
	}
}

//export TildeckMssqlStop
func TildeckMssqlStop(id C.int64_t) {
	if s := sessionOf(id); s != nil {
		s.stop()
	}
}

//export TildeckMssqlClose
func TildeckMssqlClose(id C.int64_t) {
	if s, ok := sessions.LoadAndDelete(int64(id)); ok {
		s.(*session).close()
	}
}

//export TildeckMssqlFree
func TildeckMssqlFree(data unsafe.Pointer) {
	C.free(data)
}

func main() {}
