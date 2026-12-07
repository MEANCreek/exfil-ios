package main

import (
	"os"
	"testing"
)

// web/terms.md is what Exfil PC shows; docs/TERMS.md is what the iOS app and website show.
func TestTermsCopyMatchesDocs(t *testing.T) {
	docs, err := os.ReadFile("../docs/TERMS.md")
	if err != nil {
		t.Fatal(err)
	}
	if string(docs) != termsText {
		t.Fatal("web/terms.md differs from docs/TERMS.md: copy docs/TERMS.md over it")
	}
	if termsVersion() < 1 {
		t.Fatal("no Version line in the terms")
	}
}

func TestNothingRunsBeforeTermsAreAgreed(t *testing.T) {
	before := getSettings().TermsAccepted
	defer setSetting(func(s *Settings) { s.TermsAccepted = before })

	setSetting(func(s *Settings) { s.TermsAccepted = 0 })
	a := &App{}
	if err := a.startJob("x", "x", func(func(string, ...any)) error { return nil }); err != errTerms {
		t.Fatalf("job started without agreement: %v", err)
	}
	setSetting(func(s *Settings) { s.TermsAccepted = termsVersion() })
	if err := a.startJob("x", "x", func(func(string, ...any)) error { return nil }); err != nil {
		t.Fatalf("job refused after agreement: %v", err)
	}
}
