package main

import (
	"strings"
	"unicode"
)

const longestSaid = 500

func printable(said string) string {
	line := strings.Map(func(r rune) rune {
		switch {
		case unicode.IsSpace(r):
			return ' '
		case unicode.IsPrint(r):
			return r
		default:
			return -1
		}
	}, strings.TrimSpace(strings.ToValidUTF8(said, "")))

	if letters := []rune(line); len(letters) > longestSaid {
		return string(letters[:longestSaid])
	}
	return line
}
