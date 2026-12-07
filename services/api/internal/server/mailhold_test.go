package server

import (
	"context"
	"testing"

	"github.com/pc30cc/simist/services/api/internal/config"
)

// MAIL_MODE=hold in the environment stops all sending before the panel's settings are even read (the owner's pause).
func TestEnvHoldStopsEverything(t *testing.T) {
	s := &Server{cfg: config.Config{Mail: config.MailConfig{Mode: "hold"}}} // no database: it must not be needed
	snd, src, err := s.sender(context.Background(), nil)
	if err != nil || snd.Name() != "hold" || src != "env_hold" {
		t.Fatalf("got %v %s %v", snd, src, err)
	}
	if p, err := s.pendingMailSender(context.Background()); p != nil || err != nil {
		t.Fatal("delivery must not run while held")
	}
}
