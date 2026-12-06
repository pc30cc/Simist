package mail

import "mime"

type mime_dec struct{}

func (mime_dec) subject(s string) (string, error) { return new(mime.WordDecoder).DecodeHeader(s) }
