B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=13.1
@EndOfDesignText@
'DspLink - reliable request/response session over the BLE transport (port of sixten/link.py).
'
'Fixes for the old app's failure modes (PROTOCOL.md section 6):
'- connect attempts have a hard timeout (in the transport) and are retried with backoff;
'- notifications are enabled (by the transport) before any frame is written;
'- exactly one command in flight, and a reply only counts if its cmd matches
'  (a get expects the same cmd, a set expects ACK 0x0001 with status 00);
'- a frame whose chunk write fails is abandoned and resent whole;
'- unanswered commands are resent, then the BLE link is torn down and rebuilt, then the
'  command is retried again; on final failure the caller gets a visible error;
'- a link drop is noticed immediately and the state is always visible;
'- a VOLTAGE_GET keepalive runs every ~8 s while idle.
'
'Events raised on the callback (via CallSubDelayed):
'  <EventName>_StateChanged (State As String, Detail As String)
'  <EventName>_Voltage (Volts As Double)
'States: disconnected, connecting, handshake, ready, reconnecting, closed.

Sub Class_Globals
	Type LinkResult (Ok As Boolean, Frame As DspFrame, Error As String, Rejected As Boolean)

	Private mT As BleTransport
	Private mCallback As Object
	Private mEvent As String
	Private mParser As FrameParser
	Public State As String = "disconnected"
	Public StateDetail As String = ""
	Public Info As DevInfo
	Public HasInfo As Boolean
	Public Addr As Int = 0xFFFF
	Public Stats As Map
	Public DeviceId As String = ""
	Public LastError As String = ""
	Public LastActivity As Long
	Public Closed As Boolean = True

	Private mConnected As Boolean
	Private mWaitCmd As Int = -1
	Private mReply As DspFrame
	Private mHasReply As Boolean
	Private mDropped As Boolean
	Private mCmdBusy As Boolean
	Private mConnBusy As Boolean
	Private mKeepalive As Timer

	'configuration (milliseconds)
	Public ConnectTimeoutMs As Int = 15000
	Public OpenAttempts As Int = 5 'first connect
	Public ReconnectAttempts As Int = 4 'per rebuild while a command waits
	Public Backoff() As Int
	Public HandshakeAttempts As Int = 5
	Public HandshakeTimeoutMs As Int = 1500
	Public TimeoutSingleMs As Int = 2000
	Public TimeoutMultiMs As Int = 3500
	Public Resends As Int = 2 'per connection; 3 sends in total
	Public ReconnectCycles As Int = 2 'BLE-level rebuilds to try for one command
	Public ChunkGapMs As Int = 15
	Public FrameGapMs As Int = 30
	Public LateGraceMs As Int = 200
	Public KeepaliveMs As Int = 8000 '0 = off
End Sub

Public Sub Initialize(Callback As Object, EventName As String, Transport As BleTransport)
	mCallback = Callback
	mEvent = EventName
	mT = Transport
	mT.SetLink(Me)
	mParser.Initialize
	Info = Model.NewInfo(0, 0, "?", "?")
	Backoff = Array As Int(500, 1000, 2000, 3000, 4000)
	Stats.Initialize
	For Each k As String In Array As String("connect_attempts", "connects", "drops", "timeouts", "resends", _
			"write_failures", "unsolicited", "commands", "rejected")
		Stats.Put(k, 0)
	Next
	LastActivity = DateTime.Now
	mKeepalive.Initialize("mKeepalive", 1000)
End Sub

' --- state ------------------------------------------------------------------------------

Private Sub SetState(St As String, Detail As String)
	If St <> State Or Detail <> "" Then
		If Detail <> "" Then AppLog.Info("link: " & St & " (" & Detail & ")") Else AppLog.Info("link: " & St)
	End If
	State = St
	StateDetail = Detail
	If mCallback <> Null And SubExists(mCallback, mEvent & "_StateChanged") Then
		CallSubDelayed3(mCallback, mEvent & "_StateChanged", St, Detail)
	End If
End Sub

Public Sub getReady As Boolean
	Return State = "ready" And mConnected
End Sub

'True while a command is in flight or a connect/reconnect is running.
Public Sub getBusy As Boolean
	Return mCmdBusy Or mConnBusy
End Sub

Public Sub getConnecting As Boolean
	Return mConnBusy
End Sub

Private Sub Bump(Key As String)
	Dim v As Int = Stats.Get(Key)
	Stats.Put(Key, v + 1)
End Sub

' --- transport callbacks (called by BleTransport) -----------------------------------------

Public Sub Transport_Data(Data() As Byte)
	AppLog.Debug("RX chunk " & Proto.ToHex(Data))
	For Each f As DspFrame In mParser.Feed(Data)
		AppLog.Debug("RX frame " & Proto.FrameToString(f))
		If mWaitCmd >= 0 And f.Cmd = mWaitCmd And mHasReply = False Then
			mReply = f
			mHasReply = True
		Else
			Bump("unsolicited")
			AppLog.Info("ignoring unsolicited/late frame " & Proto.FrameToString(f))
		End If
	Next
End Sub

Public Sub Transport_Disconnected
	mDropped = True
	If mConnected = False Then Return
	mConnected = False
	Bump("drops")
	AppLog.Warn("BLE link dropped")
	If Closed = False Then SetState("disconnected", "link dropped")
End Sub

' --- connection ---------------------------------------------------------------------------

'Connects and handshakes, retrying with backoff. Returns True when ready.
Public Sub Open(Id As String) As ResumableSub
	If Id <> DeviceId Then HasInfo = False 'a different DSP: forget the old ProId
	DeviceId = Id
	Closed = False
	Wait For (Establish("connecting", OpenAttempts)) Complete (Ok As Boolean)
	If Ok And KeepaliveMs > 0 Then mKeepalive.Enabled = True
	Return Ok
End Sub

'Tries to (re)connect after a drop. Returns True when ready.
Public Sub Reconnect(Attempts As Int) As ResumableSub
	If Closed Or DeviceId = "" Then Return False
	Wait For (Establish("reconnecting", Attempts)) Complete (Ok As Boolean)
	If Ok And KeepaliveMs > 0 Then mKeepalive.Enabled = True
	Return Ok
End Sub

'Closes the link for good (until Open is called again).
Public Sub Close
	Closed = True
	mKeepalive.Enabled = False
	Teardown
	SetState("closed", "")
End Sub

Private Sub Establish(StName As String, Attempts As Int) As ResumableSub
	Do While mConnBusy
		Sleep(20)
	Loop
	If mConnected And State = "ready" Then Return True
	mConnBusy = True
	For attempt = 1 To Attempts
		If Closed Then
			LastError = "link closed"
			Exit
		End If
		SetState(StName, $"attempt ${attempt}/${Attempts}"$)
		Bump("connect_attempts")
		Teardown
		mParser.Reset
		Wait For (mT.Connect(DeviceId, ConnectTimeoutMs)) Complete (Err As String)
		If Err = "" And Closed = False Then
			mConnected = True
			mDropped = False
			SetState("handshake", "")
			Wait For (Handshake) Complete (HErr As String)
			If HErr = "" Then
				Bump("connects")
				mConnBusy = False
				SetState("ready", mT.Description & ", fw " & Info.Firmware)
				Return True
			End If
			If HErr.StartsWith("REFUSE:") Then
				LastError = HErr.SubString(7)
				AppLog.Error(LastError)
				Teardown
				mConnBusy = False
				Closed = True
				mKeepalive.Enabled = False
				SetState("closed", LastError)
				Return False
			End If
			Err = HErr
		End If
		If Closed Then Err = "link closed"
		LastError = Err
		AppLog.Warn($"connect attempt ${attempt} failed: ${Err}"$)
		Teardown
		If Closed Then Exit
		If attempt < Attempts Then Sleep(Backoff(Min(attempt - 1, Backoff.Length - 1)))
	Next
	mConnBusy = False
	If Closed Then
		SetState("closed", "")
	Else
		SetState("disconnected", "gave up connecting: " & LastError)
	End If
	Return False
End Sub

Private Sub Teardown
	mConnected = False
	mT.Disconnect
End Sub

'Broadcast DEV_INFO_GET and adopt the ProId as the address (PROTOCOL.md 2, 3.4-3.5).
'Returns "", an error, or "REFUSE:..." for a device we must never write to.
Private Sub Handshake As ResumableSub
	For attempt = 1 To HandshakeAttempts
		Dim empty(0) As Byte
		Wait For (Exchange(Proto.BROADCAST, Proto.CMD_DEV_INFO_GET, empty, HandshakeTimeoutMs)) Complete (R As String)
		If R = "ok" Then
			If mReply.Payload.Length < 9 Then
				AppLog.Warn("handshake: short info reply " & Proto.ToHex(mReply.Payload))
				Continue
			End If
			Dim inf As DevInfo = Model.DecodeInfo(mReply.Payload)
			If Model.IsKnownProId(inf.ProId) = False Then
				Return $"REFUSE:Unknown device ProId 0x${Proto.Hex4(inf.ProId)} (supported: SixTen 0xF135, Six Twelve 0xF137). Nothing will be written to it."$
			End If
			If HasInfo And inf.ProId <> Info.ProId Then
				Return $"REFUSE:Reconnected to a different device (ProId 0x${Proto.Hex4(inf.ProId)}, expected 0x${Proto.Hex4(Info.ProId)}); refusing to continue."$
			End If
			Info = inf
			HasInfo = True
			Addr = inf.ProId
			AppLog.Info($"device ProId=0x${Proto.Hex4(inf.ProId)} addr=${inf.Addr} firmware ${inf.Firmware} (${inf.DateStr})"$)
			Return ""
		Else If R = "dropped" Then
			Return "link dropped during handshake"
		Else
			AppLog.Info($"handshake attempt ${attempt}: ${R}"$)
		End If
	Next
	Return "DSP did not answer the device-info handshake"
End Sub

' --- commands -----------------------------------------------------------------------------

'Sends one command and returns its matching reply as a LinkResult. Resends, then rebuilds the
'BLE link and retries again. Fails only when all of that fails, or when the DSP refuses.
Public Sub Request(Cmd As Int, Payload() As Byte) As ResumableSub
	Do While mCmdBusy
		Sleep(10)
	Loop
	mCmdBusy = True
	Wait For (RequestInner(Cmd, Payload)) Complete (Res As LinkResult)
	mCmdBusy = False
	Return Res
End Sub

Private Sub RequestInner(Cmd As Int, Payload() As Byte) As ResumableSub
	Bump("commands")
	Dim timeout As Int = TimeoutSingleMs
	If Proto.IsMulti(Cmd) Then timeout = TimeoutMultiMs
	Dim name As String = Proto.CmdName(Cmd)
	Dim last As String = "not connected"
	For cycle = 0 To ReconnectCycles
		If Closed Then
			last = "not connected"
			Exit
		End If
		If cycle > 0 Or (mConnected And State = "ready") = False Then
			Wait For (Establish("reconnecting", ReconnectAttempts)) Complete (Ok As Boolean)
			If Ok = False Then
				last = LastError
				Exit
			End If
		End If
		For send = 0 To Resends
			If send > 0 Then
				Bump("resends")
				AppLog.Info($"resending ${name} (${send}/${Resends})"$)
			End If
			Wait For (Exchange(Addr, Cmd, Payload, timeout)) Complete (R As String)
			If R = "ok" Then Return MakeResult(True, mReply, "", False)
			If R = "rejected" Then
				Bump("rejected")
				Dim msg As String = $"${name} was rejected by the DSP (status ${Proto.ToHex(mReply.Payload)})"$
				AppLog.Error(msg)
				Return MakeResult(False, mReply, msg, True)
			End If
			If R = "timeout" Then
				Bump("timeouts")
				last = $"no reply within ${NumberFormat2(timeout / 1000, 1, 1, 0, False)} s"$
				AppLog.Warn(name & ": " & last)
				Sleep(LateGraceMs) 'let a late reply arrive and be discarded
			Else If R = "dropped" Then
				last = "link dropped"
				Exit
			Else
				last = R 'write failed
				Bump("write_failures")
				AppLog.Warn(name & ": " & R)
				If mConnected = False Then Exit
				Sleep(LateGraceMs)
			End If
		Next
		If Closed Then Exit
		If cycle < ReconnectCycles Then AppLog.Warn($"${name} still unanswered (${last}); rebuilding the BLE link"$)
		Dim wasConnected As Boolean = mConnected
		Teardown
		If wasConnected Then SetState("disconnected", last)
	Next
	Dim empty As DspFrame
	Return MakeResult(False, empty, name & " failed: " & last, False)
End Sub

Private Sub MakeResult(Ok As Boolean, F As DspFrame, Err As String, Rejected As Boolean) As LinkResult
	Dim r As LinkResult
	r.Initialize
	r.Ok = Ok
	r.Frame = F
	r.Error = Err
	r.Rejected = Rejected
	Return r
End Sub

'One send + wait. Returns "ok", "rejected", "timeout", "dropped" or "write failed: ...".
Private Sub Exchange(ToAddr As Int, Cmd As Int, Payload() As Byte, TimeoutMs As Int) As ResumableSub
	mHasReply = False
	mDropped = False
	mWaitCmd = Proto.ExpectedReply(Cmd)
	Dim data() As Byte = Proto.Encode(ToAddr, Cmd, Payload)
	AppLog.Debug("TX frame " & Proto.CmdName(Cmd) & " [" & Proto.ToHex(Payload) & "]")
	Wait For (SendFrame(data)) Complete (SendErr As String)
	If SendErr <> "" Then
		mWaitCmd = -1
		Return SendErr
	End If
	Dim deadline As Long = DateTime.Now + TimeoutMs
	Do While mHasReply = False And mDropped = False And DateTime.Now < deadline
		Sleep(5)
	Loop
	mWaitCmd = -1
	If mHasReply Then
		LastActivity = DateTime.Now
		Dim r As DspFrame = mReply
		If r.Cmd = Proto.CMD_ACK And r.Payload.Length > 0 And r.Payload(0) <> 0 Then Return "rejected"
		Sleep(FrameGapMs)
		Return "ok"
	End If
	If mDropped Then Return "dropped"
	Return "timeout"
End Sub

'Writes a frame as 20-byte chunks ~15 ms apart. Returns "" or why it failed; a failed
'chunk abandons the frame (the caller resends it whole, never a partial frame).
Private Sub SendFrame(Data() As Byte) As ResumableSub
	Dim parts As List = Proto.Chunks(Data, Proto.CHUNK_SIZE)
	For i = 0 To parts.Size - 1
		If i > 0 Then Sleep(ChunkGapMs)
		If mConnected = False Then Return "dropped"
		Dim c() As Byte = parts.Get(i)
		Wait For (mT.WriteChunk(c)) Complete (Ok As Boolean)
		If Ok = False Then
			If mConnected = False Then Return "dropped"
			Return $"write failed (chunk ${i + 1}/${parts.Size})"$
		End If
		AppLog.Debug("TX chunk " & Proto.ToHex(c))
	Next
	Return ""
End Sub

' --- keepalive ----------------------------------------------------------------------------

Private Sub mKeepalive_Tick
	If Closed Then
		mKeepalive.Enabled = False
		Return
	End If
	If KeepaliveMs <= 0 Or State <> "ready" Or mCmdBusy Or mConnBusy Then Return
	If DateTime.Now - LastActivity < KeepaliveMs Then Return
	LastActivity = DateTime.Now
	KeepaliveProbe
End Sub

Private Sub KeepaliveProbe
	Dim empty(0) As Byte
	Wait For (Request(Proto.CMD_VOLTAGE_GET, empty)) Complete (R As LinkResult)
	If R.Ok Then
		If R.Frame.Payload.Length >= 2 Then
			Dim v As Double = Proto.U16(R.Frame.Payload, 0) / 100
			If mCallback <> Null And SubExists(mCallback, mEvent & "_Voltage") Then CallSubDelayed2(mCallback, mEvent & "_Voltage", v)
		End If
	Else
		AppLog.Warn("keepalive: " & R.Error)
		LastActivity = DateTime.Now
	End If
End Sub
