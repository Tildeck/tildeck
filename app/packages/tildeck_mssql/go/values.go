package main

import (
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"math"
	"regexp"
	"strconv"
	"strings"
	"time"

	mssql "github.com/microsoft/go-mssqldb"
)

type column struct {
	Name     string `json:"name"`
	IsNumber bool   `json:"isNumber"`
	text     func(value any, most int) string
}

func columnOf(kind *sql.ColumnType) column {
	c := column{Name: kind.Name(), text: textOfAny}
	name := kind.DatabaseTypeName()
	switch name {
	case "TINYINT", "SMALLINT", "INT", "BIGINT", "FLOAT":
		c.IsNumber = true
	case "DECIMAL", "MONEY", "SMALLMONEY":
		c.IsNumber = true
		c.text = func(value any, _ int) string { return string(value.([]byte)) }
	case "REAL":
		c.IsNumber = true
		c.text = func(value any, _ int) string { return textOfFloat(value.(float64), 32) }
	case "UNIQUEIDENTIFIER":
		c.text = textOfIdentifier
	case "SQL_VARIANT":
		c.text = textOfVariant
	}
	if layout := layoutOf(kind); layout != "" {
		c.text = func(value any, _ int) string { return value.(time.Time).Format(layout) }
	}
	return c
}

func layoutOf(kind *sql.ColumnType) string {
	const day, minute = "2006-01-02", "15:04:05"
	fraction := ""
	if _, scale, ok := kind.DecimalSize(); ok && scale > 0 {
		fraction = "." + strings.Repeat("0", int(scale))
	}
	switch kind.DatabaseTypeName() {
	case "DATE":
		return day
	case "TIME":
		return minute + fraction
	case "SMALLDATETIME":
		return day + " " + minute
	case "DATETIME":
		return day + " " + minute + ".000"
	case "DATETIME2":
		return day + " " + minute + fraction
	case "DATETIMEOFFSET":
		return day + " " + minute + fraction + " -07:00"
	}
	return ""
}

func textOfAny(value any, most int) string {
	switch value := value.(type) {
	case string:
		return value
	case int64:
		return strconv.FormatInt(value, 10)
	case float64:
		return textOfFloat(value, 64)
	case bool:
		if value {
			return "1"
		}
		return "0"
	case time.Time:
		text := value.Format("2006-01-02 15:04:05.9999999")
		if value.Location() != time.UTC {
			text += value.Format(" -07:00")
		}
		return text
	case []byte:
		return "0x" + strings.ToUpper(hex.EncodeToString(value[:min(len(value), most)]))
	}
	return ""
}

func textOfFloat(value float64, bits int) string {
	size := math.Abs(value)
	if size != 0 && (size < 1e-4 || size >= 1e15) {
		return strconv.FormatFloat(value, 'E', -1, bits)
	}
	return strconv.FormatFloat(value, 'f', -1, bits)
}

func textOfIdentifier(value any, most int) string {
	var identifier mssql.UniqueIdentifier
	if identifier.Scan(value) != nil {
		return textOfAny(value, most)
	}
	return identifier.String()
}

var decimal = regexp.MustCompile(`^-?[0-9]+(\.[0-9]+)?$`)

func textOfVariant(value any, most int) string {
	if text, ok := value.([]byte); ok && decimal.Match(text) {
		return string(text)
	}
	return textOfAny(value, most)
}

func encodeRow(columns []column, values []any, limits *limits) []byte {
	const oneMoreToShowTheCut = 1
	row := []byte{}
	for i, value := range values {
		if value == nil {
			row = binary.LittleEndian.AppendUint32(row, math.MaxUint32)
			continue
		}
		most := min(limits.bytesInCell, limits.bytes)
		text := columns[i].text(value, most+oneMoreToShowTheCut)
		text = text[:min(len(text), most+oneMoreToShowTheCut)]
		limits.bytes -= min(len(text), most)
		row = binary.LittleEndian.AppendUint32(row, uint32(len(text)))
		row = append(row, text...)
	}
	return row
}
