package main

import (
	"encoding/json"
	"testing"
)

func TestFixStateBools(t *testing.T) {
	in := []byte(`{"root":{"uniqueid":"X"},"username":"u","named_devices":[{"name":"iPhone","perm":"16777215","enable_legacy_ordering":"true","allow_client_commands":"false","always_use_virtual_display":false,"do":[{"cmd":"a","elevated":"true"}],"undo":[]}]}`)
	out, n, err := fixStateBools(in)
	if err != nil || n != 3 {
		t.Fatalf("n=%d err=%v", n, err)
	}
	var st struct {
		Username string `json:"username"`
		Devs     []struct {
			Perm string `json:"perm"`
			ELO  bool   `json:"enable_legacy_ordering"`
			ACC  bool   `json:"allow_client_commands"`
			UVD  bool   `json:"always_use_virtual_display"`
			Do   []struct {
				Elevated bool `json:"elevated"`
			} `json:"do"`
		} `json:"named_devices"`
	}
	if err := json.Unmarshal(out, &st); err != nil {
		t.Fatal(err, string(out))
	}
	d := st.Devs[0]
	if st.Username != "u" || d.Perm != "16777215" || !d.ELO || d.ACC || d.UVD || !d.Do[0].Elevated {
		t.Fatalf("bad result: %s", out)
	}
	if _, n, _ := fixStateBools(out); n != 0 {
		t.Fatal("second pass changed things")
	}
}
