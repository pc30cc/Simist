// Package csvexport writes statement CSV files that are safe to open in spreadsheet programs: a cell starting with
// = + - @ tab or carriage return is prefixed with a quote so it is never evaluated as a formula (OWASP CSV
// injection). A UTF-8 byte-order mark lets spreadsheet programs read Persian text correctly.
package csvexport

import (
	"encoding/csv"
	"io"
	"strings"
)

func SafeCell(s string) string {
	if s == "" {
		return s
	}
	switch s[0] {
	case '=', '+', '-', '@', '\t', '\r':
		return "'" + s
	}
	return s
}

// Write emits the BOM, the header and the rows. Numeric columns (index in numeric) are written unchanged so that
// negative amounts stay numbers; every other cell goes through SafeCell.
func Write(w io.Writer, header []string, rows [][]string, numeric map[int]bool) error {
	if _, err := io.WriteString(w, "\xEF\xBB\xBF"); err != nil {
		return err
	}
	cw := csv.NewWriter(w)
	if err := cw.Write(header); err != nil {
		return err
	}
	for _, r := range rows {
		out := make([]string, len(r))
		for i, c := range r {
			if numeric[i] && isInteger(c) {
				out[i] = c
			} else {
				out[i] = SafeCell(c)
			}
		}
		if err := cw.Write(out); err != nil {
			return err
		}
	}
	cw.Flush()
	return cw.Error()
}

func isInteger(s string) bool {
	s = strings.TrimPrefix(s, "-")
	if s == "" {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}
