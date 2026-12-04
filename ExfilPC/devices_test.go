package main

import (
	"slices"
	"testing"
)

func TestPermAllMatchesApollo(t *testing.T) {
	// crypto.h: inputs = 0x1F << 8, operations = 0x1F << 16, actions = 0x7 << 24
	if want := uint32(0x1F<<8 | 0x1F<<16 | 0x7<<24); apolloPermAll != want {
		t.Fatalf("got %#x want %#x", apolloPermAll, want)
	}
}

func TestPermPlan(t *testing.T) {
	viewList := uint32(0x3 << 24) // Apollo's default for later devices
	clients := []ApolloClient{
		{UUID: "iphone", Name: "iPhone", Perm: apolloPermAll}, // first device: already full
		{UUID: "ipad", Name: "iPad", Perm: viewList},          // later device: limited
		{UUID: "limited", Name: "Kid's tablet", Perm: viewList},
	}

	// "limited" was handled before (the user limited it in Apollo): left alone
	handled, grant := permPlan(clients, []string{"limited"}, true)
	if len(grant) != 1 || grant[0].UUID != "ipad" {
		t.Fatalf("grant = %+v", grant)
	}
	// already-full devices are remembered; the one being granted is added after it works
	if !slices.Equal(handled, []string{"limited", "iphone"}) {
		t.Fatalf("handled = %v", handled)
	}

	// Setting off: nothing granted, everything new remembered
	handled, grant = permPlan(clients, nil, false)
	if len(grant) != 0 || !slices.Equal(handled, []string{"iphone", "ipad", "limited"}) {
		t.Fatalf("off: grant=%v handled=%v", grant, handled)
	}

	// Nothing new: no change
	handled, grant = permPlan(clients, []string{"iphone", "ipad", "limited"}, true)
	if len(grant) != 0 || len(handled) != 3 {
		t.Fatalf("repeat: grant=%v handled=%v", grant, handled)
	}
}
