package main

// The operating-system layer. sys_windows.go has the real implementation;
// sys_mock.go has a pretend PC used on a Mac to develop and preview the UI.
// Both files define the same sys* functions (sysService, sysFirewallRules,
// sysRegistryClearSubkeys, sysRunInstaller, …) plus apolloTransport,
// runUI, signalRunningCopy, restartArgs, fatal and isMock.

type GPU struct {
	Name          string `json:"name"`
	DriverVersion string `json:"driverVersion"`
	DriverDate    string `json:"driverDate"` // YYYY-MM-DD, may be empty
	Vendor        string `json:"vendor"`     // nvidia, amd, intel, microsoft, other
}

type ServiceInfo struct {
	Exists  bool
	Running bool
}

type FirewallRule struct {
	Name     string // display name
	ID       string // Windows' unique rule name, used to delete it
	Enabled  bool
	Inbound  bool
	Allow    bool   // Action == "Allow"
	Action   string // Allow or Block
	Protocol string // TCP, UDP, Any, …
	Program  string // environment variables expanded; "Any" when not tied to a program
}

// AdapterPower is what the network adapter carrying the default route does to
// save power.
type AdapterPower struct {
	Name     string            // e.g. "Ethernet", "Wi-Fi"
	Desc     string            // e.g. "Realtek PCIe 2.5GbE Family Controller"
	Wireless bool              // Wi-Fi rather than Ethernet
	EEE      []AdapterProperty // Energy-Efficient Ethernet style properties that are on
	// WifiPowerSave is the power plan's "Wireless Adapter Settings > Power Saving
	// Mode" when plugged in: 0 Maximum Performance … 3 Maximum Power Saving, -1 unknown.
	WifiPowerSave int
}

type AdapterProperty struct {
	Keyword string // registry keyword, e.g. "*EEE"
	Name    string // display name, e.g. "Energy-Efficient Ethernet"
}

// StreamCounters are sampled while a phone is connected.
type StreamCounters struct {
	EncoderPercent float64 // GPU video-encode engine use, -1 if unknown
	SentBytes      uint64  // total bytes sent on all network adapters
}
