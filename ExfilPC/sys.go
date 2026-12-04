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
	Name    string
	Enabled bool
	Inbound bool
	Allow   bool
	Program string
}

// StreamCounters are sampled while a phone is connected.
type StreamCounters struct {
	EncoderPercent float64 // GPU video-encode engine use, -1 if unknown
	SentBytes      uint64  // total bytes sent on all network adapters
}
