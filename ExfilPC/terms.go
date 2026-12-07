package main

// The terms of use. web/terms.md is a copy of docs/TERMS.md (a test keeps them the
// same), so Exfil PC, the iOS app and the website all show the same words. Exfil PC
// asks for agreement before doing anything, and again when the "Version N" goes up.

import (
	_ "embed"
	"errors"
	"regexp"
	"strconv"
)

//go:embed web/terms.md
var termsText string

var termsVersionRe = regexp.MustCompile(`Version (\d+)`)

func termsVersion() int {
	if m := termsVersionRe.FindStringSubmatch(termsText); m != nil {
		if n, err := strconv.Atoi(m[1]); err == nil {
			return n
		}
	}
	return 1
}

func termsAgreed() bool { return getSettings().TermsAccepted >= termsVersion() }

var errTerms = errors.New("Agree to the terms of use first.")
