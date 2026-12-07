package csvexport

import (
	"bytes"
	"strings"
	"testing"
)

func TestSafeCell(t *testing.T) {
	for in, want := range map[string]string{
		"=HYPERLINK(\"x\")": "'=HYPERLINK(\"x\")", "+1": "'+1", "-2+3": "'-2+3", "@SUM(A1)": "'@SUM(A1)",
		"\tx": "'\tx", "plain": "plain", "": "", "فروشگاه": "فروشگاه",
	} {
		if got := SafeCell(in); got != want {
			t.Fatalf("%q -> %q want %q", in, got, want)
		}
	}
}

func TestWrite(t *testing.T) {
	var b bytes.Buffer
	err := Write(&b, []string{"id", "amount", "note"}, [][]string{{"=1", "-150", "-cmd"}, {"a", "=2", "ok"}},
		map[int]bool{1: true})
	if err != nil {
		t.Fatal(err)
	}
	s := b.String()
	if !strings.HasPrefix(s, "\xEF\xBB\xBF") {
		t.Fatal("missing BOM")
	}
	want := "\xEF\xBB\xBFid,amount,note\n'=1,-150,'-cmd\na,'=2,ok\n"
	if s != want {
		t.Fatalf("got %q", s)
	}
}
