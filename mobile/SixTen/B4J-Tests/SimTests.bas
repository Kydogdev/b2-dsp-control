B4J=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=10.3
@EndOfDesignText@
'SimTests - runs the shared DspLink and DspDevice against the simulated DSP, on a clean
'link and on an awful one (the old app's failure modes). Port of tests/test_sim.py.

Sub Class_Globals
	Public Lines As List
	Public Passed, Failed As Int
	Private States As List
	Private Voltages As Int
End Sub

Public Sub Initialize
	Lines.Initialize
	States.Initialize
End Sub

Private Sub Check(Name As String, Ok As Boolean, Detail As String)
	If Ok Then
		Passed = Passed + 1
		Lines.Add("PASS " & Name)
	Else
		Failed = Failed + 1
		Lines.Add("FAIL " & Name & IIf(Detail = "", "", "  -> " & Detail))
	End If
	Log(Lines.Get(Lines.Size - 1))
End Sub

Public Sub Link_StateChanged (State As String, Detail As String)
	States.Add(State)
End Sub

Public Sub Link_Voltage (V As Double)
	Voltages = Voltages + 1
End Sub

Private Sub MakeLink(T As BleTransport) As DspLink
	Dim l As DspLink
	l.Initialize(Me, "Link", T)
	l.ConnectTimeoutMs = 500
	l.Backoff = Array As Int(10, 20, 50)
	l.HandshakeTimeoutMs = 200
	l.TimeoutSingleMs = 150
	l.TimeoutMultiMs = 250
	l.ChunkGapMs = 0
	l.FrameGapMs = 0
	l.LateGraceMs = 20
	l.ReconnectCycles = 10
	l.OpenAttempts = 40
	l.ReconnectAttempts = 40
	l.KeepaliveMs = 0
	Return l
End Sub

Private Sub NewTransport(Seed As Int) As BleTransport
	RndSeed(Seed)
	Dim t As BleTransport
	t.Initialize(Me, "t")
	t.Clean
	t.LatencyMs = 1
	Return t
End Sub

Private Sub RandomEdit(S As DspState)
	Dim o As DspOutput = S.Outputs.Get(Rnd(0, S.Outputs.Size))
	Select Rnd(0, 6)
		Case 0
			o.GainDb = Rnd(-60, 7)
			o.Mute = Rnd(0, 5) = 0
		Case 1
			o.DelayMs = Rnd(0, 2001) / 100
		Case 2
			o.Hpf = Model.NewFilter(Rnd(20, 401), Rnd(0, 14), Rnd(0, 2) = 0)
		Case 3
			Dim b As EqBand = o.Eq.Get(Rnd(0, 31))
			b.GainDb = Rnd(-1500, 1501) / 100
			b.Q = Rnd(30, 1501) / 100
		Case 4
			Dim mx As List
			mx.Initialize
			For i = 0 To 7
				mx.Add(Rnd(0, 101))
			Next
			o.Mix = mx
		Case Else
			S.Master.GainDb = Rnd(-60, 1)
	End Select
End Sub

Private Sub DiffText(A As DspState, B As DspState) As String
	Dim d As List = Model.Diff(A, B)
	Dim sb As StringBuilder
	sb.Initialize
	sb.Append(d.Size).Append(" differences")
	For i = 0 To Min(3, d.Size) - 1
		Dim c As DspChange = d.Get(i)
		sb.Append("; ").Append(c.Desc)
	Next
	Return sb.ToString
End Sub

Public Sub Run As ResumableSub
	Wait For (TestClean) Complete (Ok As Boolean)
	For seed = 1 To 5
		Wait For (TestAwful(seed, Proto.SIXTEN_PROID)) Complete (Ok As Boolean)
	Next
	For seed = 6 To 8 'the same stress on a 12-channel Six Twelve
		Wait For (TestAwful(seed, Proto.SIXTWELVE_PROID)) Complete (Ok As Boolean)
	Next
	Wait For (TestSixTwelve) Complete (Ok As Boolean)
	Wait For (TestGenre(Proto.SIXTEN_PROID, 41, False, False)) Complete (Ok As Boolean)
	Wait For (TestGenre(Proto.SIXTEN_PROID, 42, False, True)) Complete (Ok As Boolean)
	Wait For (TestGenre(Proto.SIXTWELVE_PROID, 43, False, False)) Complete (Ok As Boolean)
	Wait For (TestGenre(Proto.SIXTEN_PROID, 44, True, False)) Complete (Ok As Boolean)
	Wait For (TestGenre(Proto.SIXTWELVE_PROID, 45, True, True)) Complete (Ok As Boolean)
	Wait For (TestGenreRefusals) Complete (Ok As Boolean)
	Wait For (TestRejected) Complete (Ok As Boolean)
	Wait For (TestUnknownDevice) Complete (Ok As Boolean)
	Wait For (TestMemories) Complete (Ok As Boolean)
	Wait For (TestStopAndDrops) Complete (Ok As Boolean)
	Wait For (TestKeepalive) Complete (Ok As Boolean)
	Wait For (TestPassword) Complete (Ok As Boolean)
	Lines.Add($"${Passed} passed, ${Failed} failed"$)
	Return True
End Sub

Private Sub TestClean As ResumableSub
	Dim t As BleTransport = NewTransport(1)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Check("sim clean: open + handshake", Ok And link.Ready And link.Addr = 0xF135, link.LastError)
	Wait For (dev.ReadAll) Complete (R As OpResult)
	Check("sim clean: read all", R.Ok, R.Msg)
	If R.Ok = False Then Return False
	Dim s As DspState = dev.State
	Dim o0 As DspOutput = s.Outputs.Get(0)
	Check("sim clean: 10 outputs x 31 bands, CH1 HPF 2200 BW12 on, names", s.Outputs.Size = 10 And o0.Eq.Size = 31 And s.InputEq.Size = 31 _
		And o0.Hpf.Freq = 2200 And o0.Hpf.FType = 1 And o0.Hpf.Enabled And s.PresetNames.Get(2) = "1" And s.Voltage = 13.84, "")
	Check("sim clean: read state equals the device", Model.Diff(s, t.Dev.S).Size = 0, DiffText(s, t.Dev.S))
	Dim target As DspState = Model.CopyState(s)
	For i = 1 To 30
		RandomEdit(target)
	Next
	dev.Pending.Clear
	dev.Queue(Model.Diff(s, target))
	Dim n As Int = dev.Pending.Size
	Wait For (dev.Flush(True, 3)) Complete (R2 As OpResult)
	Check($"sim clean: ${n} edits applied and verified"$, R2.Ok And dev.Pending.Size = 0, R2.Msg)
	Check("sim clean: device holds exactly the target", Model.Diff(t.Dev.S, target).Size = 0, DiffText(t.Dev.S, target))
	Check("sim clean: our read-back agrees", Model.Diff(dev.State, target).Size = 0, DiffText(dev.State, target))
	Check("sim clean: no resends, timeouts or unsolicited frames", link.Stats.Get("resends") = 0 And link.Stats.Get("timeouts") = 0 _
		And link.Stats.Get("unsolicited") = 0, link.Stats.As(String))
	'newest value wins in the queue
	Dim q As DspState = Model.CopyState(dev.State)
	Dim qo As DspOutput = q.Outputs.Get(4)
	qo.GainDb = -30
	dev.Queue(Model.Diff(dev.State, q))
	qo.GainDb = -31
	dev.Queue(Model.Diff(dev.State, q))
	Dim pc As DspChange = dev.Pending.Get(0)
	Check("queue: a newer edit of the same parameter replaces the old one", dev.Pending.Size = 1 And pc.Desc.Contains("-31"), pc.Desc)
	Wait For (dev.Flush(True, 3)) Complete (R3 As OpResult)
	Dim so As DspOutput = t.Dev.S.Outputs.Get(4)
	Check("queue: only the newest value reaches the device", R3.Ok And so.GainDb = -31, so.GainDb)
	link.Close
	Check("close -> closed state", link.State = "closed", link.State)
	Return True
End Sub

Private Sub TestAwful(Seed As Int, Id As Int) As ResumableSub
	Dim t As BleTransport = NewTransport(Seed)
	t.Dev.SetModel(Id)
	t.Awful
	t.LateDelayMs = 300
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	If Ok = False Then
		Check($"sim awful ${Model.ProfileFor(Id).Name} seed ${Seed}: open"$, False, link.LastError)
		Return False
	End If
	Dim tries As Int = 0
	Dim R As OpResult
	Do While tries < 3
		Wait For (dev.ReadAll) Complete (R1 As OpResult)
		R = R1
		If R.Ok Then Exit
		tries = tries + 1
	Loop
	If R.Ok = False Then
		Check($"sim awful ${Model.ProfileFor(Id).Name} seed ${Seed}: read all"$, False, R.Msg)
		Return False
	End If
	Dim target As DspState = Model.CopyState(dev.State)
	For i = 1 To 40
		RandomEdit(target)
	Next
	dev.Pending.Clear
	dev.Queue(Model.Diff(dev.State, target))
	Dim n As Int = dev.Pending.Size
	'like the app: on a final failure the edits stay pending and the user presses Apply again
	Dim attempts As Int = 0
	Dim R2 As OpResult
	Do While attempts < 5
		attempts = attempts + 1
		Wait For (dev.Flush(True, 3)) Complete (R3 As OpResult)
		R2 = R3
		If R2.Ok Then Exit
		If dev.Pending.Size = 0 Then dev.Queue(Model.Diff(dev.State, target))
	Loop
	Dim st As Map = link.Stats
	Check($"sim awful ${Model.ProfileFor(Id).Name} seed ${Seed}: ${n} edits all landed (apply presses ${attempts}; drops ${st.Get("drops")}, resends ${st.Get("resends")}, timeouts ${st.Get("timeouts")}, connects ${st.Get("connects")}/${st.Get("connect_attempts")})"$, _
		R2.Ok And Model.Diff(t.Dev.S, target).Size = 0 And dev.Pending.Size = 0, R2.Msg & " / " & DiffText(t.Dev.S, target))
	link.Close
	Return True
End Sub

Private Sub TestRejected As ResumableSub
	Dim t As BleTransport = NewTransport(7)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Wait For (dev.ReadAll) Complete (R As OpResult)
	t.Dev.RejectCmd = Proto.CMD_GAIN_SET
	Dim target As DspState = Model.CopyState(dev.State)
	Dim o As DspOutput = target.Outputs.Get(1)
	o.GainDb = -7
	dev.Queue(Model.Diff(dev.State, target))
	t.Dev.Received.Clear
	Wait For (dev.Flush(True, 3)) Complete (R2 As OpResult)
	Dim sends As Int = 0
	For Each c As Int In t.Dev.Received
		If c = Proto.CMD_GAIN_SET Then sends = sends + 1
	Next
	Check("rejected set: visible error, not retried, edit kept as unsaved", R2.Ok = False And R2.Msg.Contains("rejected") And sends = 1 _
		And dev.Pending.Size = 1, R2.Msg & " sends=" & sends)
	link.Close
	Return True
End Sub

Private Sub TestUnknownDevice As ResumableSub
	Dim t As BleTransport = NewTransport(8)
	t.Dev.ProId = 0xF136
	Dim link As DspLink = MakeLink(t)
	link.OpenAttempts = 3
	t.Dev.Received.Clear
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Dim onlyInfo As Boolean = True
	For Each c As Int In t.Dev.Received
		If c <> Proto.CMD_DEV_INFO_GET Then onlyInfo = False
	Next
	Check("unknown ProId: refused, link closed, nothing but the info broadcast sent", Ok = False And link.Closed And onlyInfo _
		And link.LastError.Contains("F136"), link.LastError)
	Dim empty(0) As Byte
	Wait For (link.Request(Proto.CMD_GAIN_SET, empty)) Complete (LR As LinkResult)
	Check("unknown ProId: later requests fail without writing", LR.Ok = False And t.Dev.Received.Size = 1, LR.Error)
	Return True
End Sub

Private Sub TestMemories As ResumableSub
	Dim t As BleTransport = NewTransport(9)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Wait For (dev.ReadAll) Complete (R As OpResult)
	'make memory 3 (slot 4) different, then read it without loading it
	Dim m4 As DspState = t.Dev.Mem.Get(4)
	Dim mo As DspOutput = m4.Outputs.Get(0)
	mo.GainDb = -21
	Wait For (dev.ReadMemory(4)) Complete (Mem As DspState)
	Dim rmo As DspOutput = Mem.Outputs.Get(0)
	Dim lo As DspOutput = dev.State.Outputs.Get(0)
	Check("read memory with pst = slot (live untouched)", dev.LastError = "" And rmo.GainDb = -21 And lo.GainDb <> -21, dev.LastError)
	'save live settings into memory 2 (slot 3)
	Dim target As DspState = Model.CopyState(dev.State)
	Dim o As DspOutput = target.Outputs.Get(3)
	o.DelayMs = 3.21
	dev.Queue(Model.Diff(dev.State, target))
	Wait For (dev.Flush(True, 3)) Complete (R1 As OpResult)
	Wait For (dev.PresetSave(3, "  Road trip  ")) Complete (R2 As OpResult)
	Dim m3 As DspState = t.Dev.Mem.Get(3)
	Dim m3o As DspOutput = m3.Outputs.Get(3)
	Check("preset save (20-byte name): verified by read-back", R2.Ok And R2.Msg = "Road trip" And m3o.DelayMs = 3.21 _
		And t.Dev.S.PresetNames.Get(3) = "Road trip", R2.Msg)
	t.Dev.StrictNameLen = 22
	Wait For (dev.PresetSave(5, "Loud")) Complete (R3 As OpResult)
	Check("preset save falls back to the 22-byte name form when refused", R3.Ok And t.Dev.S.PresetNames.Get(5) = "Loud", R3.Msg)
	t.Dev.StrictNameLen = 30
	Wait For (dev.PresetSave(6, "Nope")) Complete (R4 As OpResult)
	Check("preset save refused twice -> visible error", R4.Ok = False And R4.Msg.Contains("rejected"), R4.Msg)
	dev.Queue(Model.Diff(dev.State, Model.FactoryDefaults(Proto.SIXTEN_PROID)))
	Wait For (dev.PresetSave(6, "x")) Complete (R5 As OpResult)
	Check("preset save refuses while edits are unsent", R5.Ok = False And R5.Msg.Contains("unsent"), R5.Msg)
	dev.Pending.Clear
	'load memory 3 (slot 4)
	Wait For (dev.PresetLoad(4)) Complete (R6 As OpResult)
	Wait For (dev.ReadAll) Complete (R7 As OpResult)
	Dim lo2 As DspOutput = dev.State.Outputs.Get(0)
	Check("preset load then re-read shows the memory's settings", R6.Ok And R7.Ok And lo2.GainDb = -21 And dev.State.PresetCurrent = 4, R6.Msg & R7.Msg)
	link.Close
	Return True
End Sub

Private Sub TestStopAndDrops As ResumableSub
	Dim t As BleTransport = NewTransport(10)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	States.Clear
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Wait For (dev.ReadAll) Complete (R As OpResult)
	'MUTE ALL jumps the queue: the flush stops between commands and keeps the rest pending
	Dim target As DspState = Model.CopyState(dev.State)
	For ch = 0 To 9
		Dim o As DspOutput = target.Outputs.Get(ch)
		o.DelayMs = ch + 1
	Next
	dev.Queue(Model.Diff(dev.State, target))
	StopSoon(dev)
	Wait For (dev.Flush(True, 3)) Complete (R1 As OpResult)
	Check("stop request halts the flush between commands, rest stays pending", R1.Stopped And dev.Pending.Size > 0 And dev.Pending.Size < 10, _
		"pending " & dev.Pending.Size)
	dev.StopRequested = False
	dev.Pending.Clear
	'link drop in the middle: the link notices, rebuilds and the command still completes
	t.DoDrop
	Dim ms As DspMaster = Model.NewMaster(-12, False, False)
	dev.Queue(Array(Model.SetMaster(ms)))
	Wait For (dev.Flush(True, 3)) Complete (R2 As OpResult)
	Check("link drop: state shown at once, reconnected, edit applied", R2.Ok And States.IndexOf("disconnected") >= 0 And t.Dev.S.Master.GainDb = -12 _
		And link.Stats.Get("drops") >= 1 And t.Connects >= 2, R2.Msg & " " & States.As(String))
	'a failed chunk write abandons the frame and resends it whole
	t.FailNextWrites = 1
	Dim eqTarget As DspState = Model.CopyState(dev.State)
	Dim b As EqBand = Model.GetOut(eqTarget, 0).Eq.Get(5)
	b.GainDb = -4.5
	dev.Queue(Model.Diff(dev.State, eqTarget))
	Wait For (dev.Flush(True, 3)) Complete (R3 As OpResult)
	Dim sb As EqBand = Model.GetOut(t.Dev.S, 0).Eq.Get(5)
	Check("failed chunk write: whole frame resent, edit applied", R3.Ok And sb.GainDb = -4.5 And link.Stats.Get("write_failures") = 1, R3.Msg)
	'a late reply is ignored and never taken for the next command's answer
	t.ReplyLate = 1
	t.LateDelayMs = 200
	Dim empty(0) As Byte
	Wait For (link.Request(Proto.CMD_VOLTAGE_GET, empty)) Complete (LR As LinkResult)
	t.ReplyLate = 0
	Sleep(300)
	Wait For (link.Request(Proto.CMD_MASTERVOL_GET, empty)) Complete (LR2 As LinkResult)
	Check("late replies are dropped as unsolicited; the next reply matches its own command", LR2.Ok And LR2.Frame.Cmd = Proto.CMD_MASTERVOL_GET _
		And link.Stats.Get("unsolicited") >= 1, LR.Error & " / " & link.Stats.As(String))
	'when the DSP is gone for good the error is visible and the edit stays unsaved
	t.ConnectFail = 1
	link.ReconnectAttempts = 3
	link.ReconnectCycles = 1
	t.DoDrop
	Dim ms2 As DspMaster = Model.NewMaster(-5, False, False)
	dev.Queue(Array(Model.SetMaster(ms2)))
	Wait For (dev.Flush(True, 3)) Complete (R4 As OpResult)
	Check("DSP unreachable: bounded retries, visible error, edit kept", R4.Ok = False And dev.Pending.Size = 1 And link.State = "disconnected", R4.Msg)
	link.Close
	Return True
End Sub

Private Sub StopSoon(Dev As DspDevice)
	Sleep(1)
	Do While Dev.Pending.Size > 7
		Sleep(1)
	Loop
	Dev.StopRequested = True
End Sub

Private Sub TestPassword As ResumableSub
	Dim t As BleTransport = NewTransport(12)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	t.Dev.Password = "4711"
	Wait For (dev.PasswordGet) Complete (R As OpResult)
	Check("password: read with 0x0005", R.Ok And R.Msg = "4711", R.Msg)
	Wait For (dev.PasswordSet("Ab3!x")) Complete (R2 As OpResult)
	Check("password: set, ACKed and verified by read-back", R2.Ok And t.Dev.Password = "Ab3!x", R2.Msg)
	t.Dev.Received.Clear
	Wait For (dev.PasswordSet("with space")) Complete (R3 As OpResult)
	Check("password: an invalid one is refused before anything is sent", R3.Ok = False And t.Dev.Received.Size = 0, R3.Msg)
	Wait For (dev.PasswordSet(Model.DEFAULT_PASSWORD)) Complete (R4 As OpResult)
	Check("password: reset to 000000", R4.Ok And t.Dev.Password = "000000", R4.Msg)
	t.Dev.RejectCmd = Proto.CMD_PASSWORD_SET
	Wait For (dev.PasswordSet("9999")) Complete (R5 As OpResult)
	Check("password: a refusal is reported", R5.Ok = False And R5.Msg.Contains("rejected"), R5.Msg)
	link.Close
	Return True
End Sub

Private Sub TestSixTwelve As ResumableSub
	Dim t As BleTransport = NewTransport(21)
	t.Dev.SetModel(Proto.SIXTWELVE_PROID)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM12")) Complete (Ok As Boolean)
	Check("Six Twelve: handshake adopts ProId 0xF137 as the address, 12 outputs", Ok And link.Addr = 0xF137 And dev.NOut = 12 _
		And dev.Profile.Name = "Six Twelve", link.LastError)
	t.Dev.Received.Clear
	Wait For (dev.ReadAll) Complete (R As OpResult)
	Dim eqGets As Int = 0
	For Each c As Int In t.Dev.Received
		If c = Proto.CMD_EQ_MULTI_GET Then eqGets = eqGets + 1
	Next
	Check("Six Twelve: full read (12 outputs, 12 output EQ gets, 12x8 mixer) equals the device", R.Ok And dev.State.Outputs.Size = 12 _
		And eqGets = 12 And Model.GetOut(dev.State, 11).Mix.Size = 8 And Model.Diff(dev.State, t.Dev.S).Size = 0, R.Msg & " eq gets " & eqGets)
	'edits on CH11 and CH12
	Dim target As DspState = Model.CopyState(dev.State)
	Edits.SetValue(target, "o10.gain", -7.5, True)
	Edits.SetValue(target, "o11.delay", 1.25, True)
	Edits.SetValue(target, "o10.hpf.freq", 31, True)
	Edits.SetValue(target, "e11.6.gain", -3.5, False)
	Edits.SetValue(target, "x11.7", 55, False)
	Edits.SetValue(target, "o11.lim.thr", -12, False)
	Wait For (dev.ApplyTarget(target)) Complete (R2 As OpResult)
	Dim d12 As DspOutput = t.Dev.S.Outputs.Get(11)
	Dim d11 As DspOutput = t.Dev.S.Outputs.Get(10)
	Dim mx As Int = d12.Mix.Get(7)
	Dim eb As EqBand = d12.Eq.Get(6)
	Check("Six Twelve: edits on CH11/CH12 applied and verified", R2.Ok And Model.Diff(t.Dev.S, target).Size = 0 And d11.GainDb = -7.5 _
		And d12.GainDb = -7.5 And d12.DelayMs = 1.25 And mx = 55 And eb.GainDb = -3.5 And d12.Limiter.ThresholdDb = -12, R2.Msg)
	'memory save and verify
	Wait For (dev.PresetSave(4, "Twelve")) Complete (R3 As OpResult)
	Dim m4 As DspState = t.Dev.Mem.Get(4)
	Dim m4o As DspOutput = m4.Outputs.Get(11)
	Check("Six Twelve: memory save verified by read-back (12 outputs)", R3.Ok And m4.Outputs.Size = 12 And m4o.DelayMs = 1.25, R3.Msg)
	'mismatch: a SixTen-shaped target is refused before anything is sent
	t.Dev.Received.Clear
	Wait For (dev.ApplyTarget(Model.FactoryDefaults(Proto.SIXTEN_PROID))) Complete (R4 As OpResult)
	Check("10-channel settings on a Six Twelve: refused with 'output count differs', nothing sent", R4.Ok = False _
		And R4.Msg.Contains("output count differs (12 vs 10)") And t.Dev.Received.Size = 0, R4.Msg)
	link.Close
	'and the reverse: 12-channel settings on a SixTen
	Dim t2 As BleTransport = NewTransport(22)
	Dim link2 As DspLink = MakeLink(t2)
	Dim dev2 As DspDevice
	dev2.Initialize(Null, "", link2)
	Wait For (link2.Open("SIM")) Complete (Ok2 As Boolean)
	Wait For (dev2.ReadAll) Complete (R5 As OpResult)
	t2.Dev.Received.Clear
	Wait For (dev2.ApplyTarget(Model.FactoryDefaults(Proto.SIXTWELVE_PROID))) Complete (R6 As OpResult)
	Check("12-channel settings on a SixTen: refused, nothing sent", R6.Ok = False And R6.Msg.Contains("output count differs (10 vs 12)") _
		And t2.Dev.Received.Size = 0, R6.Msg)
	link2.Close
	Return True
End Sub

'Genre presets on the simulator: memory 1 is a tuned baseline with a bass lift on the input EQ.
Private Sub TestGenre(Id As Int, Seed As Int, AwfulLink As Boolean, LiveDiffers As Boolean) As ResumableSub
	Dim t As BleTransport = NewTransport(Seed)
	t.Dev.SetModel(Id)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Dim what As String = Model.ProfileFor(Id).Name & IIf(AwfulLink, " (awful link)", "") & IIf(LiveDiffers, " (live differs from memory 1)", "")
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Wait For (dev.ReadAll) Complete (R0 As OpResult)
	Dim base As DspState = Model.CopyState(dev.State)
	Dim b0 As DspOutput = base.Outputs.Get(0)
	b0.GainDb = -4
	base.InputEq.Set(0, Model.NewBand(20, 8, 4.32, 0, False))
	Wait For (dev.ApplyTarget(base)) Complete (R1 As OpResult)
	Wait For (dev.PresetSave(2, "Tuned")) Complete (R2 As OpResult)
	If LiveDiffers Then
		Dim live As DspState = Model.CopyState(dev.State)
		Dim lo As DspOutput = live.Outputs.Get(1)
		lo.DelayMs = 2.5
		Wait For (dev.ApplyTarget(live)) Complete (R3 As OpResult)
	End If
	Dim liveBefore As DspState = Model.CopyState(t.Dev.S)
	If AwfulLink Then
		t.Awful
		t.ConnectFail = 0.3 'still awful, but leaves room to finish
		t.LateDelayMs = 300
	End If
	Dim attempts As Int = 0
	Dim R As OpResult
	Do While attempts < 3
		attempts = attempts + 1
		Wait For (dev.CreateGenrePresets(Genres.DefaultPlan)) Complete (RR As OpResult)
		R = RR
		If R.Ok Or AwfulLink = False Then Exit
	Loop
	t.Clean
	Dim names As String = t.Dev.S.PresetNames.Get(3) & "," & t.Dev.S.PresetNames.Get(4) & "," & t.Dev.S.PresetNames.Get(5) & "," & t.Dev.S.PresetNames.Get(6)
	Check($"genre presets ${what}: created, verified, named Rock,Rap,Pop,Acoustic (runs ${attempts})"$, R.Ok And names = "Rock,Rap,Pop,Acoustic", R.Msg & " / " & names)
	Dim rock As DspState = t.Dev.Mem.Get(3)
	Dim ro As DspOutput = rock.Outputs.Get(0)
	Dim kept As EqBand = rock.InputEq.Get(0)
	Dim fl As StringBuilder
	fl.Initialize
	For Each b As EqBand In rock.InputEq
		If b.GainDb <> 0 And b.Freq <> 20 Then fl.Append(b.Freq).Append(",")
	Next
	Dim bl As DspOutput = base.Outputs.Get(3)
	Dim rl As DspOutput = rock.Outputs.Get(3)
	Check($"genre presets ${what}: Rock = memory 1 tuning, gains -4 dB, existing input EQ kept, genre bands added"$, ro.GainDb = -8 _
		And kept.GainDb = 8 And fl.ToString = "60,400,3000,10000," And rl.Hpf.Freq = bl.Hpf.Freq And rl.Lpf.Freq = bl.Lpf.Freq, ro.GainDb & " " & fl.ToString)
	Dim rap As DspState = t.Dev.Mem.Get(4)
	Dim rapo As DspOutput = rap.Outputs.Get(rap.Outputs.Size - 1)
	Dim baseLast As DspOutput = base.Outputs.Get(base.Outputs.Size - 1)
	Check($"genre presets ${what}: Rap trimmed 6 dB on the last channel too"$, rapo.GainDb = baseLast.GainDb - 6, "")
	Check($"genre presets ${what}: live settings restored"$, Model.Diff(t.Dev.S, liveBefore).Size = 0, DiffText(t.Dev.S, liveBefore))
	Dim m1 As DspState = t.Dev.Mem.Get(2)
	Dim m1o As DspOutput = m1.Outputs.Get(0)
	Dim m1e As EqBand = m1.InputEq.Get(0)
	Dim m1x As EqBand = m1.InputEq.Get(3)
	Check($"genre presets ${what}: memory 1 untouched"$, m1o.GainDb = -4 And m1e.GainDb = 8 And m1x.GainDb = 0 And t.Dev.S.PresetNames.Get(2) = "Tuned", "")
	link.Close
	Return True
End Sub

'Refusals write nothing at all.
Private Sub TestGenreRefusals As ResumableSub
	Dim t As BleTransport = NewTransport(31)
	Dim link As DspLink = MakeLink(t)
	Dim dev As DspDevice
	dev.Initialize(Null, "", link)
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	Wait For (dev.ReadAll) Complete (R0 As OpResult)
	'memory 1 with only 3 free input-EQ bands
	Dim m1 As DspState = t.Dev.Mem.Get(2)
	For i = 0 To 27
		Dim b As EqBand = m1.InputEq.Get(i)
		b.GainDb = -1
	Next
	t.Dev.Applied.Clear
	Wait For (dev.CreateGenrePresets(Genres.DefaultPlan)) Complete (R1 As OpResult)
	Check("genre presets refused (too few free input-EQ bands in memory 1), nothing written", R1.Ok = False And R1.Msg.Contains("unused bands") _
		And t.Dev.Applied.Size = 0, R1.Msg)
	Dim bad As List
	bad.Initialize
	bad.Add(Array(1, "Rock"))
	Wait For (dev.CreateGenrePresets(bad)) Complete (R2 As OpResult)
	Dim bad2 As List
	bad2.Initialize
	bad2.Add(Array(2, "Polka"))
	Wait For (dev.CreateGenrePresets(bad2)) Complete (R3 As OpResult)
	Check("genre presets refused for memory 1 as a target and an unknown genre, nothing written", R2.Ok = False And R2.Msg.Contains("base") _
		And R3.Ok = False And R3.Msg.Contains("Polka") And t.Dev.Applied.Size = 0, R2.Msg & " / " & R3.Msg)
	dev.Queue(Array(Model.SetMaster(Model.NewMaster(-10, False, False))))
	Wait For (dev.CreateGenrePresets(Genres.DefaultPlan)) Complete (R4 As OpResult)
	Check("genre presets refused with unsent changes, nothing written", R4.Ok = False And R4.Msg.Contains("unsent") And t.Dev.Applied.Size = 0, R4.Msg)
	dev.Pending.Clear
	link.Close
	Return True
End Sub

Private Sub TestKeepalive As ResumableSub
	Dim t As BleTransport = NewTransport(11)
	Dim link As DspLink = MakeLink(t)
	link.KeepaliveMs = 300
	Voltages = 0
	Wait For (link.Open("SIM")) Complete (Ok As Boolean)
	t.Dev.Received.Clear
	Sleep(2500)
	Dim probes As Int = 0
	For Each c As Int In t.Dev.Received
		If c = Proto.CMD_VOLTAGE_GET Then probes = probes + 1
	Next
	Check("keepalive: VOLTAGE_GET while idle, voltage reported", probes >= 2 And Voltages >= 2, probes & " probes, " & Voltages & " events")
	link.Close
	Return True
End Sub
