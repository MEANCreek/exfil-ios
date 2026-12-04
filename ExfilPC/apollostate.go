package main

// Older Apollo versions saved the per-device switches in sunshine_state.json
// as text ("true"). Current Apollo reads them as real booleans and crashes on
// start with "type must be boolean, but is string". repairApolloState turns
// that text back into true/false before Apollo starts.

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var apolloStateBoolKeys = []string{"enable_legacy_ordering", "allow_client_commands", "always_use_virtual_display"}

// fixStateBools returns the repaired file and how many values it changed.
func fixStateBools(data []byte) ([]byte, int, error) {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	var root map[string]any
	if err := dec.Decode(&root); err != nil {
		return nil, 0, err
	}
	n := 0
	fix := func(m map[string]any, key string) {
		s, ok := m[key].(string)
		if !ok {
			return
		}
		switch strings.ToLower(strings.TrimSpace(s)) {
		case "true", "1", "yes", "on", "enabled":
			m[key] = true
		default:
			m[key] = false
		}
		n++
	}
	devs, _ := root["named_devices"].([]any)
	for _, d := range devs {
		dev, ok := d.(map[string]any)
		if !ok {
			continue
		}
		for _, k := range apolloStateBoolKeys {
			fix(dev, k)
		}
		for _, list := range []string{"do", "undo"} {
			cmds, _ := dev[list].([]any)
			for _, c := range cmds {
				if cm, ok := c.(map[string]any); ok {
					fix(cm, "elevated")
				}
			}
		}
	}
	if n == 0 {
		return data, 0, nil
	}
	out, err := json.MarshalIndent(root, "", "    ")
	return out, n, err
}

func repairApolloState(logf func(string, ...any)) error {
	path := apolloStatePath()
	data, err := os.ReadFile(path)
	if err != nil {
		return nil // no state yet
	}
	fixed, n, err := fixStateBools(data)
	if err != nil || n == 0 {
		return nil // not ours to fix; Apollo reports unreadable files itself
	}
	dir := filepath.Join(sysDataDir(), "backups")
	_ = os.MkdirAll(dir, 0o755)
	backup := filepath.Join(dir, "sunshine_state.json."+time.Now().Format("20060102-150405")+".bak")
	if err := os.WriteFile(backup, data, 0o644); err != nil {
		return fmt.Errorf("couldn't back up sunshine_state.json: %w", err)
	}
	if err := os.WriteFile(path, fixed, 0o644); err != nil {
		return fmt.Errorf("couldn't repair sunshine_state.json: %w", err)
	}
	logf("Repaired %d paired-device setting(s) that newer Apollo can't read (backup in %s)", n, backup)
	return nil
}
