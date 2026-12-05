package main

// Device permissions. Apollo gives full control only to the first device
// paired; later ones can only list apps and view streams, so launching shows
// "Permission denied" and touch, mouse and keyboard do nothing. With "Give new
// devices full control" on (the default), Exfil PC gives each device full
// control the first time it sees it, and never again: if you later limit a
// device in Apollo's page, Exfil PC leaves it alone.

import (
	"errors"
	"slices"
)

// apolloPermAll is what Exfil needs, from crypto::PERM in Apollo's src/crypto.h:
// every input (controller, touch, pen, mouse, keyboard 0x1F00), the clipboard
// both ways (0x30000) and every action (list, view, launch 0x7000000). It
// leaves out file upload and download (0xC0000) and server commands
// (0x100000), which Exfil doesn't use; Apollo's page can still grant them.
const apolloPermAll uint32 = 0x07031F00

// permPlan decides, for devices seen for the first time, which to grant.
// handled is the list of devices already dealt with; the result is the new
// list and the devices to give full control. When fullForNew is off, new
// devices are just remembered, so turning the setting on later only affects
// devices paired after that.
func permPlan(clients []ApolloClient, handled []string, fullForNew bool) (newHandled []string, grant []ApolloClient) {
	newHandled = slices.Clone(handled)
	for _, c := range clients {
		if c.UUID == "" || slices.Contains(handled, c.UUID) {
			continue
		}
		if fullForNew && c.Perm&apolloPermAll != apolloPermAll {
			grant = append(grant, c)
			continue // remembered once the grant works
		}
		newHandled = append(newHandled, c.UUID)
	}
	return newHandled, grant
}

// grantFullControl applies permPlan and returns clients with the new permissions.
func (a *App) grantFullControl(clients []ApolloClient) []ApolloClient {
	st := getSettings()
	handled, grant := permPlan(clients, st.PermHandled, !st.LimitNewDevices)
	for _, g := range grant {
		perm := g.Perm | apolloPermAll
		if err := a.api.setPerm(g, perm); err != nil {
			logLine("full control for " + g.Name + ": " + err.Error())
			continue // try again next time
		}
		logLine("Gave " + g.Name + " full control")
		handled = append(handled, g.UUID)
		for i := range clients {
			if clients[i].UUID == g.UUID {
				clients[i].Perm = perm
			}
		}
	}
	if !slices.Equal(handled, st.PermHandled) {
		settingsMu.Lock()
		settings.PermHandled = handled
		settingsMu.Unlock()
		if err := saveSettings(); err != nil {
			logLine("saving settings: " + err.Error())
		}
	}
	return clients
}

// doFullControl is the device row's "Full control" button.
func (a *App) doFullControl(logf func(string, ...any), uuid string) error {
	clients, err := a.api.clients()
	if err != nil {
		return err
	}
	for _, c := range clients {
		if c.UUID == uuid {
			logf("Giving %s full control: touch, mouse, keyboard, controllers, clipboard and launching games", c.Name)
			return a.api.setPerm(c, c.Perm|apolloPermAll)
		}
	}
	return errors.New("that device isn't paired any more")
}

func setFullControlForNew(on bool) error {
	settingsMu.Lock()
	settings.LimitNewDevices = !on
	settingsMu.Unlock()
	return saveSettings()
}
