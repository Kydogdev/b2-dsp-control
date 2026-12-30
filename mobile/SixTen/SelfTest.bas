B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'SelfTest - checks the pure logic (framing, checksum, parser, encoders/decoders, diff,
'validation, JSON round-trip, time alignment, draft edits) against known vectors from
'PROTOCOL.md and real captures of the DSP. Shared by the phone app (More > Run self tests)
'and the B4J console test runner.
'
'FixtureJson   = Shared Files/sample-fixture.json (sample DSP settings fixture)
'CaptureTxt    = Shared Files/capture-readall.txt (every RX chunk of a real read-all, 2026-10-07)
'ExpectedJson  = Shared Files/capture-expected.json (the same capture decoded by the Python tool)

Sub Process_Globals
	Private Results As List
	Private Passed, Failed As Int
End Sub

'Returns a Map: passed (Int), failed (Int), lines (List of String).
Public Sub RunAll(FixtureJson As String, CaptureTxt As String, ExpectedJson As String) As Map
	Results.Initialize
	Passed = 0
	Failed = 0
	Model.Init
	Try
		TestFrames
	Catch
		Check("frames: no exception", False, LastException.Message)
	End Try
	Try
		TestParser
	Catch
		Check("parser: no exception", False, LastException.Message)
	End Try
	Try
		TestCapture(CaptureTxt, ExpectedJson)
	Catch
		Check("capture: no exception", False, LastException.Message)
	End Try
	Try
		TestJson(FixtureJson)
	Catch
		Check("json: no exception", False, LastException.Message)
	End Try
	Try
		TestDiffAndGuards(FixtureJson)
	Catch
		Check("diff: no exception", False, LastException.Message)
	End Try
	Try
		TestValidation
	Catch
		Check("validation: no exception", False, LastException.Message)
	End Try
	Try
		TestMisc
	Catch
		Check("misc: no exception", False, LastException.Message)
	End Try
	Try
		TestCurves
	Catch
		Check("curves: no exception", False, LastException.Message)
	End Try
	Try
		TestRew
	Catch
		Check("REW: no exception", False, LastException.Message)
	End Try
	Try
		TestGenres
	Catch
		Check("genres: no exception", False, LastException.Message)
	End Try
	Try
		TestSixTwelve
	Catch
		Check("Six Twelve: no exception", False, LastException.Message)
	End Try
	Try
		TestPhase2Edits
	Catch
		Check("phase 2 edits: no exception", False, LastException.Message)
	End Try
	Results.Add($"${Passed} passed, ${Failed} failed"$)
	Return CreateMap("passed": Passed, "failed": Failed, "lines": Results)
End Sub

Private Sub Check(Name As String, Ok As Boolean, Detail As String)
	If Ok Then
		Passed = Passed + 1
		Results.Add("PASS " & Name)
	Else
		Failed = Failed + 1
		Results.Add("FAIL " & Name & IIf(Detail = "", "", "  -> " & Detail))
	End If
End Sub

Private Sub CheckHex(Name As String, Got() As Byte, ExpectHex As String)
	Dim want() As Byte = Proto.FromHex(ExpectHex)
	Check(Name, Proto.BytesEqual(Got, want), "got " & Proto.ToHex(Got) & ", want " & Proto.ToHex(want))
End Sub

Private Sub Frame(Addr As Int, Cmd As Int, Payload() As Byte) As Byte()
	Return Proto.Encode(Addr, Cmd, Payload)
End Sub

Private Sub NoBytes As Byte()
	Dim b(0) As Byte
	Return b
End Sub

' --- framing and encoders ------------------------------------------------------------------

Private Sub TestFrames
	Check("checksum of empty payload is 0", Proto.Checksum(NoBytes) = 0, "")
	Check("checksum of password payload is 0xFEE0", Proto.Checksum(Proto.FromHex("30 30 30 30 30 30 00 00")) = 0xFEE0, "")
	CheckHex("device-info broadcast (capture)", Frame(Proto.BROADCAST, Proto.CMD_DEV_INFO_GET, NoBytes), "55 ff ff ff 03 00 00 00 00 00")
	CheckHex("PRESET_INFO_GET (capture)", Frame(0xF135, Proto.CMD_PRESET_INFO_GET, NoBytes), "55 ff 35 f1 01 01 00 00 00 00")
	CheckHex("PRESET_NAME_MULTI_GET (capture)", Frame(0xF135, Proto.CMD_PRESET_NAME_MULTI_GET, NoBytes), "55 ff 35 f1 04 01 00 00 00 00")
	CheckHex("PASSWORD_SET 000000 (capture)", Frame(0xF135, Proto.CMD_PASSWORD_SET, Proto.FromHex("30 30 30 30 30 30 00 00")), "55 FF 35 F1 06 00 08 00 30 30 30 30 30 30 00 00 E0 FE")
	Dim o As DspOutput = Model.NewOutput
	o.GainDb = -10
	Dim c As DspChange = Model.SetOutputGain(0, o)
	CheckHex("GAIN_SET CH1 -10 dB (PROTOCOL 4.15)", Frame(0xF135, c.Cmd, c.Payload), "55 FF 35 F1 01 03 06 00 00 00 18 FC 00 00 EC FE")
	Check("GAIN_SET key", c.Key = "gain/0", c.Key)
	Dim o9 As DspOutput = Model.NewOutput
	o9.GainDb = 3
	Dim c9 As DspChange = Model.SetOutputGain(8, o9)
	CheckHex("GAIN_SET CH9 +3 dB (real log)", Frame(0xF135, c9.Cmd, c9.Payload), "55 ff 35 f1 01 03 06 00 00 08 2c 01 00 00 cb ff")
	Dim e As DspChange = Model.SetEqBand(2, 10, Model.NewBand(250, 3, 4.32, 0, False))
	CheckHex("EQ_SET CH3 band 11 (PROTOCOL 4.15)", Frame(0xF135, e.Cmd, e.Payload), "55 FF 35 F1 01 07 0C 00 00 02 0A 00 FA 00 2C 01 B0 01 00 00 1C FE")
	CheckHex("EQ_MULTI_GET CH1 (PROTOCOL 4.15)", Frame(0xF135, Proto.CMD_EQ_MULTI_GET, Proto.FromHex("00 00 1F 00")), "55 FF 35 F1 02 06 04 00 00 00 1F 00 E1 FF")
	CheckHex("VOLTAGE_GET (PROTOCOL 4.15)", Frame(0xF135, Proto.CMD_VOLTAGE_GET, NoBytes), "55 FF 35 F1 01 20 00 00 00 00")
	'EQ_MULTI_SET header seen in the capture: pst 0, ch 3, 31 bands, band 0 = 20 Hz 0 dB Q 4.32
	Dim body(4 + 8 * 31) As Byte
	body(1) = 3
	body(2) = 31
	body(4) = 0x14
	body(8) = Proto.ToByte(0xB0)
	body(9) = 1
	Dim big() As Byte = Frame(0xF135, 0x0702, body)
	CheckHex("EQ_MULTI_SET block header (capture)", Proto.SubBytes(big, 0, 20), "55 ff 35 f1 02 07 fc 00 00 03 1f 00 14 00 00 00 b0 01 00 00")
	Dim h As DspChange = Model.SetFilter("hpf", 0, Model.NewFilter(3150, 11, True))
	CheckHex("HPF_SET CH1 3150 Hz LR24 on", h.Payload, "00 00 4E 0C 0B 00")
	Dim l As DspChange = Model.SetFilter("lpf", 1, Model.NewFilter(4500, 11, False))
	CheckHex("LPF_SET CH2 off has bypass 1", l.Payload, "00 01 94 11 0B 01")
	Dim d As DspChange = Model.SetDelay(4, OutWithDelay(1.46))
	CheckHex("DELAY_SET CH5 1.46 ms = 146", d.Payload, "00 04 92 00 00")
	CheckHex("MASTERVOL_SET -20 dB muted", Model.SetMaster(Model.NewMaster(-20, True, False)).Payload, "30 F8 01 00")
	CheckHex("NG_SET -90 dB on", Model.SetNoiseGate(-90, True).Payload, "A6 FF 00")
	CheckHex("SRC_ATTEN_SET 73", Model.SetSrcAtten(73).Payload, "49")
	CheckHex("LIMIT_SET CH1 0 dB atk 0.1 rel 1", Model.SetLimiter(0, Model.NewLimiter(0, 0.1, 1)).Payload, "00 00 00 00 01 00 01 00")
	CheckHex("MIXER_SET CH1 IN5", Model.SetMix(0, Array(0, 0, 0, 0, 100, 0, 0, 0)).Payload, "00 08 00 00 00 00 64 00 00 00")
	Check("set commands expect ACK", Proto.ExpectedReply(Proto.CMD_GAIN_SET) = Proto.CMD_ACK And Proto.ExpectedReply(Proto.CMD_PRESET_LOAD) = Proto.CMD_ACK, "")
	Check("gets expect the same cmd", Proto.ExpectedReply(Proto.CMD_GAIN_MULTI_GET) = Proto.CMD_GAIN_MULTI_GET, "")
	Check("multi timeouts", Proto.IsMulti(0x0602) And Proto.IsMulti(0x0106) And Proto.IsMulti(0x0604) And Not(Proto.IsMulti(0x0301)) And Not(Proto.IsMulti(0x2001)), "")
	Dim parts As List = Proto.Chunks(big, 20)
	Dim lastPart() As Byte = parts.Get(parts.Size - 1)
	Check("262-byte frame -> 14 chunks of <= 20", parts.Size = 14 And lastPart.Length = 2, parts.Size & " chunks")
End Sub

Private Sub OutWithDelay(Ms As Double) As DspOutput
	Dim o As DspOutput = Model.NewOutput
	o.DelayMs = Ms
	Return o
End Sub

' --- parser ----------------------------------------------------------------------------------

Private Sub TestParser
	Dim pay(252) As Byte
	For i = 0 To 251
		pay(i) = Proto.ToByte(i)
	Next
	Dim a() As Byte = Proto.Encode(0xF135, Proto.CMD_EQ_MULTI_GET, pay)
	a(1) = 0x7B
	Dim b() As Byte = Proto.Encode(0xF135, Proto.CMD_ACK, Proto.FromHex("00 00"))
	b(1) = 0x7C
	Dim p As FrameParser
	p.Initialize
	Dim got As List
	got.Initialize
	Dim cl As List = Proto.Chunks(Proto.Concat(a, b), 20)
	For i = 0 To cl.Size - 1
		Dim c() As Byte = cl.Get(i)
		got.AddAll(p.Feed(c))
	Next
	Dim ok As Boolean = got.Size = 2
	If ok Then
		Dim f0 As DspFrame = got.Get(0)
		Dim f1 As DspFrame = got.Get(1)
		ok = f0.Cmd = Proto.CMD_EQ_MULTI_GET And f1.Cmd = Proto.CMD_ACK And Proto.BytesEqual(f0.Payload, pay) And f0.B1 = 0x7B
	End If
	Check("parser reassembles chunks and keeps the trailing frame", ok, got.Size & " frames")

	'garbage, a corrupted frame and a bogus huge length must not stall it
	Dim good() As Byte = Proto.Encode(0xF135, Proto.CMD_VOLTAGE_GET, Proto.FromHex("68 05"))
	Dim corrupt() As Byte = Proto.Concat(good, NoBytes)
	corrupt(9) = Proto.ToByte(Bit.Xor(Bit.And(corrupt(9), 0xFF), 0xFF))
	Dim stream() As Byte = Proto.Concat(Proto.Concat(Proto.FromHex("00 13"), corrupt), Proto.FromHex("55 ff 35 f1 01 20 ff ff"))
	stream = Proto.Concat(Proto.Concat(stream, "junk".GetBytes("ASCII")), good)
	Dim p2 As FrameParser
	p2.Initialize
	Dim g2 As List = p2.Feed(stream)
	Dim ok2 As Boolean = g2.Size = 1
	If ok2 Then
		Dim fv As DspFrame = g2.Get(0)
		ok2 = Proto.BytesEqual(fv.Payload, Proto.FromHex("68 05"))
	End If
	Check("parser resyncs after garbage, corruption and a huge length", ok2 And p2.BadChecksums >= 1, g2.Size & " frames, bad=" & p2.BadChecksums)

	'a real ACK notification: one 20-byte chunk, zero padded
	Dim p3 As FrameParser
	p3.Initialize
	Dim g3 As List = p3.Feed(Proto.FromHex("55 65 35 f1 01 00 01 00 00 00 00 00 00 00 00 00 00 00 00 00"))
	Dim ok3 As Boolean = g3.Size = 1
	If ok3 Then
		Dim fa As DspFrame = g3.Get(0)
		ok3 = fa.Cmd = Proto.CMD_ACK And fa.Payload.Length = 1 And fa.Payload(0) = 0 And fa.B1 = 0x65 And p3.Buffered = 0
	End If
	Check("real zero-padded ACK chunk parses, padding skipped", ok3, "")

	'a frame split right inside the header
	Dim p4 As FrameParser
	p4.Initialize
	Dim n1 As Int = p4.Feed(Proto.FromHex("55 02 35 f1 03")).Size
	Dim g4 As List = p4.Feed(Proto.FromHex("00 09 00 35 f1 02 01 00 0f 19 09 03 a3 fe 00"))
	Dim ok4 As Boolean = n1 = 0 And g4.Size = 1
	If ok4 Then
		Dim fi As DspFrame = g4.Get(0)
		Dim inf As DevInfo = Model.DecodeInfo(fi.Payload)
		ok4 = inf.ProId = 0xF135 And inf.Firmware = "1.0.15" And inf.DateStr = "2025-09-03" And inf.Addr = 2
	End If
	Check("real DEV_INFO reply split in the header decodes (ProId F135, fw 1.0.15, 2025-09-03)", ok4, "")
End Sub

' --- real capture: a complete read-all -------------------------------------------------------

Private Sub TestCapture(CaptureTxt As String, ExpectedJson As String)
	If CaptureTxt = "" Or ExpectedJson = "" Then
		Check("capture files available", False, "capture-readall.txt / capture-expected.json not found")
		Return
	End If
	Dim p As FrameParser
	p.Initialize
	Dim s As DspState = Model.NewState(10)
	Dim frames, errors As Int
	Dim firstErr As String = ""
	For Each line As String In Regex.Split(Chr(10), CaptureTxt)
		line = line.Trim
		If line = "" Then Continue
		For Each f As DspFrame In p.Feed(Proto.FromHex(line))
			frames = frames + 1
			If f.Cmd = Proto.CMD_ACK Then Continue
			Dim e As String = Model.ApplyReply(s, f.Cmd, f.Payload, 10, -1)
			If e <> "" Then
				errors = errors + 1
				If firstErr = "" Then firstErr = e
			End If
		Next
	Next
	'the session: handshake + 22 read-all replies + a gain change (2 ACKs) + 2 read-backs
	Check("capture: 27 frames, no checksum errors, all decoded", frames = 27 And p.BadChecksums = 0 And errors = 0, _
		$"frames=${frames} bad=${p.BadChecksums} errors=${errors} ${firstErr}"$)
	Dim jp As JSONParser
	jp.Initialize(ExpectedJson)
	Dim em As Map = jp.NextObject
	Dim want As DspState = Model.FromJson(em)
	Check("capture: expected JSON parses", want.IsInitialized, Model.LastError)
	If want.IsInitialized = False Then Return
	Dim d As List = Model.Diff(s, want)
	Check("capture: decoded state equals the Python tool's decode", d.Size = 0, DescList(d))
	Check("capture: voltage 13.88 V", Abs(s.Voltage - 13.88) < 0.001, "" & s.Voltage)
	Check("capture: device info", s.HasInfo And s.Info.Firmware = "1.0.15" And s.Info.DateStr = "2025-09-03", s.Info.Firmware)
	Dim namesOk As Boolean = s.PresetNames.Size = 8
	For i = 0 To 7
		Dim n1 As String = s.PresetNames.GetDefault(i, "?")
		Dim n2 As String = want.PresetNames.GetDefault(i, "!")
		If n1 <> n2 Then namesOk = False
	Next
	Check("capture: 8 preset names incl. NUL-padded idx 1", namesOk, s.PresetNames.Size & " names")
	Check("capture: preset info current=2 startup=2 valid=0x00FF", s.PresetCurrent = 2 And s.PresetStartup = 2 And s.PresetValid = 0xFF, "")
	Dim o1 As DspOutput = s.Outputs.Get(0)
	Check("capture: CH1 HPF 3150 Hz LR24 on, gain -4 dB", o1.Hpf.Freq = 3150 And o1.Hpf.FType = 11 And o1.Hpf.Enabled And o1.GainDb = -4, _
		o1.Hpf.Freq & " " & o1.Hpf.FType & " " & o1.GainDb)
	Check("capture: noise gate -90 dB on, source attenuation 73", s.NgThreshold = -90 And s.NgEnabled And s.SrcAtten = 73, "")
	Check("capture: decoded state validates", Model.Validate(s).Size = 0, Model.JoinList(Model.Validate(s), "; "))
End Sub

Private Sub DescList(L As List) As String
	Dim sb As StringBuilder
	sb.Initialize
	For Each c As DspChange In L
		If sb.Length > 0 Then sb.Append("; ")
		sb.Append(c.Desc)
		If sb.Length > 400 Then Exit
	Next
	Return sb.ToString
End Sub

' --- JSON ------------------------------------------------------------------------------------

Private Sub ParseFixture(FixtureJson As String) As DspState
	Dim jp As JSONParser
	jp.Initialize(FixtureJson)
	Return Model.FromJson(jp.NextObject)
End Sub

Private Sub TestJson(FixtureJson As String)
	If FixtureJson = "" Then
		Check("fixture file available", False, "sample-fixture.json not found")
		Return
	End If
	Dim s As DspState = ParseFixture(FixtureJson)
	Check("fixture JSON parses", s.IsInitialized, Model.LastError)
	If s.IsInitialized = False Then Return
	Check("fixture: 10 outputs x 31 bands, 8 mixer inputs, 31 input bands", s.Outputs.Size = 10 And Model.GetOut(s, 0).Eq.Size = 31 _
		And Model.GetOut(s, 9).Mix.Size = 8 And s.InputEq.Size = 31, "")
	Check("fixture validates", Model.Validate(s).Size = 0, Model.JoinList(Model.Validate(s), "; "))
	Dim o1 As DspOutput = s.Outputs.Get(0)
	Dim mix1 As Int = o1.Mix.Get(4)
	Check("fixture: CH1 gain -4, HPF 3150 LR24, LPF off, IN5 = 100", o1.GainDb = -4 And o1.Hpf.Freq = 3150 And o1.Hpf.FType = 11 _
		And o1.Lpf.Enabled = False And mix1 = 100, "")
	Dim gen As JSONGenerator
	gen.Initialize(Model.ToJson(s, Edits.DefaultNames, Edits.DefaultInputNames))
	Dim txt As String = gen.ToPrettyString(2)
	Dim jp As JSONParser
	jp.Initialize(txt)
	Dim m2 As Map = jp.NextObject
	Dim back As DspState = Model.FromJson(m2)
	Check("JSON round trip parses", back.IsInitialized, Model.LastError)
	If back.IsInitialized = False Then Return
	Check("JSON round trip: no differences", Model.Diff(s, back).Size = 0 And Model.Diff(back, s).Size = 0, DescList(Model.Diff(s, back)))
	Check("JSON output has format, channel_names and string filter types", m2.Get("format") = "sixten-settings/1" _
		And m2.ContainsKey("channel_names") And m2.ContainsKey("input_names") And txt.Contains(QUOTE & "LR24" & QUOTE), "")
	Dim pm As Map = m2.Get("presets")
	Dim pn As Map = pm.Get("names")
	Check("JSON presets.names has string keys", pn.ContainsKey("2") And pn.Get("7") = "6", "")

	'mixer given as an unordered map must still map by input name
	Dim mm As Map = CreateMap("BT_R": 7, "IN1": 1, "BT_L": 6, "IN2": 2, "IN3": 3, "IN6": 5, "IN4": 4, "IN5": 0)
	Dim om As Map = m2.Get("outputs").As(List).Get(0)
	om.Put("mix", mm)
	Dim back2 As DspState = Model.FromJson(m2)
	Dim o0 As DspOutput = back2.Outputs.Get(0)
	Dim mx0 As Int = o0.Mix.Get(0)
	Dim mx5 As Int = o0.Mix.Get(5)
	Dim mx7 As Int = o0.Mix.Get(7)
	Check("mixer map is read by input name", mx0 = 1 And mx5 = 5 And mx7 = 7, Model.JoinList(o0.Mix, ","))

	'errors are reported, not crashes
	Dim bad As DspState = Model.FromJson(CreateMap("format": "something-else"))
	Check("wrong format is rejected", bad.IsInitialized = False And Model.LastError.Contains("sixten-settings/1"), Model.LastError)
	m2.Remove("noise_gate")
	Dim bad2 As DspState = Model.FromJson(m2)
	Check("missing section is rejected with a message", bad2.IsInitialized = False And Model.LastError <> "", Model.LastError)
	Dim m3 As Map = CreateMap("format": "sixten-settings/1", "master": CreateMap("gain_db": 0, "mute": False), "outputs": EmptyList, _
		"input_eq": EmptyList, "noise_gate": CreateMap("threshold_db": -120, "enabled": False))
	Dim bad3 As DspState = Model.FromJson(m3)
	Check("missing source_atten is rejected", bad3.IsInitialized = False And Model.LastError.Contains("source_atten"), Model.LastError)
End Sub

' --- diff and guards -------------------------------------------------------------------------

Private Sub TestDiffAndGuards(FixtureJson As String)
	Dim dev As DspState = Model.FactoryDefaults(0xF135)
	If FixtureJson <> "" Then
		Dim fx As DspState = ParseFixture(FixtureJson)
		If fx.IsInitialized Then dev = fx
	End If
	Dim draft As DspState = Model.CopyState(dev)
	Check("copy has no differences", Model.Diff(dev, draft).Size = 0, "")
	Dim o9 As DspOutput = draft.Outputs.Get(8)
	o9.GainDb = o9.GainDb + 3
	Dim ch As List = Edits.Changes(dev, draft)
	Dim ok As Boolean = ch.Size = 1
	If ok Then
		Dim it As ChangeItem = ch.Get(0)
		ok = it.Key = "gain/8" And it.Guard = ""
	End If
	Check("one gain edit -> one GAIN_SET, no guard for +3 dB", ok, ch.Size & " changes")
	'the copy must be deep
	Dim d0 As DspOutput = dev.Outputs.Get(8)
	Check("copy is deep", d0.GainDb <> o9.GainDb, "")
	o9.GainDb = d0.GainDb + 7
	Dim it2 As ChangeItem = Edits.Changes(dev, draft).Get(0)
	Check("gain jump over 6 dB needs explicit Apply", it2.Guard.Contains("jump"), it2.Guard)
	o9.GainDb = d0.GainDb
	d0.Mute = True
	Dim it3 As ChangeItem = Edits.Changes(dev, draft).Get(0)
	Check("unmute needs explicit Apply", it3.Guard = "unmute", it3.Guard)
	d0.Mute = False
	o9.GainDb = d0.GainDb - 20
	Dim it4 As ChangeItem = Edits.Changes(dev, draft).Get(0)
	Check("a big cut is not guarded", it4.Guard = "", it4.Guard)
	o9.GainDb = d0.GainDb
	draft.Master.Mute = Not(dev.Master.Mute)
	Dim eqb As EqBand = Model.GetOut(draft, 2).Eq.Get(10)
	eqb.GainDb = 3
	Dim keys As List
	keys.Initialize
	For Each c As DspChange In Model.Diff(dev, draft)
		keys.Add(c.Key)
	Next
	Check("master and EQ edits keyed and ordered like the PC tool", Model.JoinList(keys, ",") = "master,eq/2/10", Model.JoinList(keys, ","))
	Check("GroupOf", Model.GroupOf("eq/2/10") = "eq/2" And Model.GroupOf("eq/in/3") = "eq/in" And Model.GroupOf("gain/4") = "gain", "")
	Check("ChangeFor matches the encoder", Proto.BytesEqual(Model.ChangeFor("gain/8", draft).Payload, Model.SetOutputGain(8, o9).Payload), "")
	Dim other As DspState = Model.NewState(9)
	Check("SameShape detects a different channel count", Model.SameShape(dev, other) <> "", "")
	'linked L/R edits
	Dim lk As DspState = Model.CopyState(dev)
	Edits.SetValue(lk, "o2.gain", -12, True)
	Edits.SetValue(lk, "o2.hpf.freq", 315, True)
	Edits.SetValue(lk, "o2.delay", 1.234, True)
	Edits.SetValue(lk, "o2.phase", True, True)
	Dim a As DspOutput = lk.Outputs.Get(2)
	Dim b As DspOutput = lk.Outputs.Get(3)
	Dim dv As DspOutput = dev.Outputs.Get(3)
	Check("Link L/R copies gain and crossover to the partner", b.GainDb = -12 And b.Hpf.Freq = 315 And a.GainDb = -12, "")
	Check("Link L/R never copies delay or phase", a.DelayMs = 1.23 And b.DelayMs = dv.DelayMs And a.Phase And b.Phase = dv.Phase, a.DelayMs & " " & b.DelayMs)
	Edits.SetValue(lk, "o9.gain", 9, True)
	Dim o10 As DspOutput = lk.Outputs.Get(9)
	Dim o9b As DspOutput = lk.Outputs.Get(8)
	Check("values are clamped (+9 -> +6) and CH10 links to CH9", o10.GainDb = 6 And o9b.GainDb = 6, o10.GainDb & "")
	Check("dirty marks", Edits.IsDirty(dev, lk, "o2.gain") And Edits.IsDirty(dev, lk, "o2.delay") And Not(Edits.IsDirty(dev, lk, "o0.gain")), "")
	Dim custom As List = Edits.DefaultNames
	custom.Set(2, "Mid L")
	Check("friendly change text", Edits.Friendly("CH3 gain -4 dB", custom) = "CH3 Mid L: gain -4 dB" _
		And Edits.Friendly("CH4 gain -4 dB", custom) = "CH4: gain -4 dB", Edits.Friendly("CH4 gain -4 dB", custom))
	Check("no CH1 CH1 labels; generic default names CH1..CH12", Edits.ChannelLabel(0, Edits.DefaultNames) = "CH1" _
		And Edits.ChannelLabel(2, custom) = "CH3  Mid L" And Edits.DefaultNames.Size = 12, Edits.ChannelLabel(0, Edits.DefaultNames))
End Sub

' --- validation ------------------------------------------------------------------------------

Private Sub TestValidation
	Dim s As DspState = Model.FactoryDefaults(0xF135)
	Check("factory defaults validate", Model.Validate(s).Size = 0, Model.JoinList(Model.Validate(s), "; "))
	Dim o As DspOutput = s.Outputs.Get(0)
	o.GainDb = 7
	o.DelayMs = 21
	o.Lpf = Model.NewFilter(1000, 1, True)
	o.Hpf = Model.NewFilter(2000, 14, True)
	Dim b As EqBand = o.Eq.Get(0)
	b.Q = 0.2
	s.NgThreshold = -50
	s.SrcAtten = 101
	Dim errs As List = Model.Validate(s)
	Dim all As String = Model.JoinList(errs, " | ")
	Check("validation catches gain, delay, filter type, HPF>LPF, Q, noise gate, source", errs.Size = 7 And all.Contains("CH1 gain dB") _
		And all.Contains("delay") And all.Contains("hpf type") And all.Contains("above LPF") And all.Contains("EQ1 Q") _
		And all.Contains("Noise gate") And all.Contains("Source"), all)
	Dim s2 As DspState = Model.FactoryDefaults(0xF135)
	Dim o2 As DspOutput = s2.Outputs.Get(1)
	o2.GainDb = -60
	o2.DelayMs = 20
	s2.Master.GainDb = 6
	Check("limits themselves are allowed", Model.Validate(s2).Size = 0, Model.JoinList(Model.Validate(s2), "; "))
End Sub

' --- misc ------------------------------------------------------------------------------------

Private Sub TestMisc
	Dim r As List = Model.AlignDelays(Array(1.0, 1.5, -1.0, 0.8))
	Dim r0 As Double = r.Get(0)
	Dim r1 As Double = r.Get(1)
	Dim r2 As Double = r.Get(2)
	Dim r3 As Double = r.Get(3)
	Check("time alignment: farthest 0 ms, 0.5 m nearer = 1.46 ms, unknown = -1", r0 = 1.46 And r1 = 0 And r2 = -1 And r3 = 2.04, Model.JoinList(r, ","))
	Dim want As String = "100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100|100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100|100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100|0,0,100,0,0,0,100,0|0,0,0,100,0,0,0,100|50,50,0,0,0,0,50,50|100,100,0,0,0,0,100,100"
	Dim sb As StringBuilder
	sb.Initialize
	For ch = 0 To 9
		If ch > 0 Then sb.Append("|")
		Dim pf As DspProfile = Model.ProfileFor(0xF135)
		sb.Append(Model.JoinList(Model.DefaultMix(pf.Site(ch), pf.Side(ch)), ","))
	Next
	Check("factory mixer defaults match the PC tool", sb.ToString = want, sb.ToString)
	Dim names As Map = Model.DecodePresetNames(Proto.FromHex("02 02 41 42 20 20 03 00 00 00 00"))
	Dim okn As Boolean = names.IsInitialized
	If okn Then
		Dim na As String = names.GetDefault(2, "?")
		Dim nb As String = names.GetDefault(3, "?")
		okn = na = "AB" And nb = ""
	End If
	Check("preset names: derived record size, space and NUL padding", okn, "")
	Dim bad As Map = Model.DecodePresetNames(Proto.FromHex("05 01"))
	Check("preset names: nonsense length is an error, not a crash", bad.IsInitialized = False, "")
	Dim s As DspState = Model.NewState(10)
	Check("short GAIN reply is an error, not a crash", Model.ApplyReply(s, Proto.CMD_GAIN_MULTI_GET, Proto.FromHex("00 0A 00"), 10, -1).Contains("too short"), "")
	Check("wrong channel count is an error", Model.ApplyReply(s, Proto.CMD_GAIN_MULTI_GET, Proto.FromHex("00 01 00 00 00 00"), 10, -1).Contains("expected 10"), "")
	Check("EQ reply for the wrong channel is an error", _
		Model.ApplyReply(s, Proto.CMD_EQ_MULTI_GET, Proto.Concat(Proto.FromHex("00 03 1F 00"), EmptyBands), 10, 2).Contains("asked for CH3"), "")
	Check("StepFreq 1/12 octave", Edits.StepFreq(1000, 1) = 1060 And Edits.StepFreq(1000, -1) = 945 And Edits.StepFreq(20, -1) = 20 And Edits.StepFreq(20, 1) = 21, _
		Edits.StepFreq(1000, 1) & "," & Edits.StepFreq(1000, -1))
	Check("memory name cleaning", CleanName("  Bass  boost!  ") = "Bass  boost!" And CleanName("") = "3" And CleanName("ABCDEFGHIJKLMNOPQRSTUVWXYZ") = "ABCDEFGHIJKLMNOPQRST", "")
End Sub

' --- curve maths (reference values from the PC GUI's JavaScript, ported to Python) ----------

Private Sub Near(A As Double, B As Double, Tol As Double) As Boolean
	Return Abs(A - B) <= Tol
End Sub

Private Sub MagDb(F As Double, Fc As Double, TypeName As String, High As Boolean) As Double
	Return 20 * EqMath.Log10(EqMath.FilterMag(F, Fc, Model.FilterTypes.IndexOf(TypeName), High))
End Sub

Private Sub TestCurves
	EqMath.Init
	Check("graph grid: 240 points 20 Hz .. 20 kHz", EqMath.Freqs.Length = 240 And Near(EqMath.Freqs(0), 20, 0.001) _
		And Near(EqMath.Freqs(120), 641.6617, 0.001) And Near(EqMath.Freqs(239), 20000, 0.01), "")
	Check("peaking: gain at the centre, 1.8838 dB an octave above (6 dB, Q 1)", Near(EqMath.PeakDb(1000, 1000, 6, 1), 6, 0.0001) _
		And Near(EqMath.PeakDb(2000, 1000, 6, 1), 1.8838, 0.0001), EqMath.PeakDb(2000, 1000, 6, 1))
	Check("peaking: -6 dB Q 4.32 one octave below = -0.1501 dB", Near(EqMath.PeakDb(500, 1000, -6, 4.32), -0.1501, 0.0001), "")
	Check("BW24 low-pass -3.0103 dB at fc; BW6 -10 dB at 3 fc", Near(MagDb(1000, 1000, "BW24", False), -3.0103, 0.0001) _
		And Near(MagDb(3000, 1000, "BW6", False), -10, 0.0001), "")
	Check("LR24 low-pass -24.609 dB an octave up; LR48 high-pass at 100/80 Hz -1.3472 dB", Near(MagDb(2000, 1000, "LR24", False), -24.609, 0.001) _
		And Near(MagDb(100, 80, "LR48", True), -1.3472, 0.0001), "")
	Check("BW12 high-pass an octave below = -12.3045 dB", Near(MagDb(500, 1000, "BW12", True), -12.3045, 0.0001), "")
	Check("Bessel: BS24 LP -3.0103 at fc, -13.4053 at 2 fc; BS12 HP at fc/4 -20.3611", Near(MagDb(1000, 1000, "BS24", False), -3.0103, 0.001) _
		And Near(MagDb(2000, 1000, "BS24", False), -13.4053, 0.001) And Near(MagDb(250, 1000, "BS12", True), -20.3611, 0.001), _
		Model.FmtNum(MagDb(2000, 1000, "BS24", False)) & " " & Model.FmtNum(MagDb(250, 1000, "BS12", True)))
	Dim bands As List
	bands.Initialize
	bands.Add(Model.NewBand(1000, 6, 1, 0, False))
	bands.Add(Model.NewBand(1000, 6, 1, 0, True)) 'bypassed: no effect
	Dim c() As Double = EqMath.EqCurve(bands)
	Dim mx As Double = -99
	For Each v As Double In c
		mx = Max(mx, v)
	Next
	Check("EQ curve sums active bands only", Near(mx, 6, 0.1) And Near(c(0), 0, 0.01), Model.FmtNum(mx))
	Dim o As DspOutput = Model.NewOutput
	o.Hpf = Model.NewFilter(1000, 11, True)
	o.Lpf = Model.NewFilter(1000, 11, False)
	Dim xo() As Double = EqMath.XoCurve(o)
	Check("crossover curve: LR24 HP at 1 kHz, deep at 20 Hz, flat at 20 kHz", Near(xo(239), 0, 0.01) And xo(0) < -100, Model.FmtNum(xo(239)) & " " & Model.FmtNum(xo(0)))
	Check("channel colours follow the factory sites", EqMath.ChannelColor(10, 0) = EqMath.ChannelColor(10, 1) And EqMath.ChannelColor(10, 9) = 0xFFFF7A7A _
		And EqMath.ChannelColor(12, 11) = 0xFFFF7A7A And EqMath.ChannelColor(12, 8) <> EqMath.ChannelColor(12, 6) And EqMath.ChannelColor(10, 8) <> EqMath.ChannelColor(10, 9), "")
End Sub

' --- REW filter files (same sample as tests/test_autoeq.py) -----------------------------------

Private Sub RewSample As String
	Dim l As List
	l.Initialize
	l.AddAll(Array As String("Filter Settings file", "", "Room EQ V5.31", "Dated: Oct 8, 2026 1:23:45 AM", "", "Notes:", "", "Equaliser: Generic", "Average 1", _
		"Filter  1: ON  PK       Fc   63.70 Hz  Gain  -6.40 dB  Q  4.360", _
		"Filter  2: ON  PK       Fc   1.25 kHz  Gain   2.00 dB  Q  1.000", _
		"Filter  3: ON  LS       Fc   100.0 Hz  Gain   3.00 dB", _
		"Filter  4: OFF None", _
		"Filter  5: ON  PK       Fc   25000 Hz  Gain -20.00 dB  Q  20.00", _
		"Filter  6: ON  PK       Fc   250,5 Hz  Gain  -3,0 dB  Q  2,5"))
	Return Model.JoinList(l, Chr(13) & Chr(10))
End Sub

Private Sub TestRew
	Dim r As Map = EqMath.ParseRew(RewSample)
	Dim ok As Boolean = r.Get("ok")
	Check("REW sample parses", ok, r.Get("error"))
	If ok = False Then Return
	Dim bands As List = r.Get("bands")
	Dim sb As StringBuilder
	sb.Initialize
	For Each b As EqBand In bands
		If sb.Length > 0 Then sb.Append(" ")
		sb.Append(b.Freq).Append("/").Append(Model.FmtNum(b.GainDb)).Append("/").Append(Model.FmtNum(b.Q))
	Next
	Check("REW: same as Python (64,-6.4,4.36) (250,-3,2.5) (1250,2,1) (20000,-15,15); kHz and decimal commas", _
		sb.ToString = "64/-6.4/4.36 250/-3/2.5 1250/2/1 20000/-15/15", sb.ToString)
	Dim ws As List = r.Get("warnings")
	Dim all As String = Model.JoinList(ws, " | ")
	Check("REW warnings: LS skipped, out-of-range limited, OFF line silent", all.Contains("LS") And all.Contains("limited") And ws.Size = 2, all)
	Dim r2 As Map = EqMath.ParseRew("* freq spl" & Chr(10) & "20 80" & Chr(10))
	Dim ok2 As Boolean = r2.Get("ok")
	Dim e2 As String = r2.Get("error")
	Check("REW: a measurement file is rejected with a message", ok2 = False And e2.Contains("no filters"), e2)
	Dim many As StringBuilder
	many.Initialize
	For i = 1 To 32
		many.Append("Filter " & i & ": ON PK Fc " & (40 + i * 10) & " Hz Gain -1.0 dB Q 2.0").Append(Chr(10))
	Next
	Dim r3 As Map = EqMath.ParseRew(many.ToString)
	Dim ok3 As Boolean = r3.Get("ok")
	Dim e3 As String = r3.Get("error")
	Check("REW: more than 31 filters is an error", ok3 = False And e3.Contains("32 filters"), e3)
	Dim full As List = EqMath.FillBands(bands)
	Dim b0 As EqBand = full.Get(0)
	Dim b5 As EqBand = full.Get(5)
	Dim b30 As EqBand = full.Get(30)
	Dim sortedOk As Boolean = True
	For i = 1 To full.Size - 1
		Dim p1 As EqBand = full.Get(i - 1)
		Dim p2 As EqBand = full.Get(i)
		If p1.Freq > p2.Freq Then sortedOk = False
	Next
	Check("Use these filters: 31 bands placed in nearest frequency slots, sorted ascending", full.Size = 31 And sortedOk _
		And b0.Freq = 20 And b0.GainDb = 0 And b5.Freq = 64 And Abs(b5.GainDb - (-6.4)) < 0.01 And b30.Freq = 20000 And Abs(b30.GainDb - (-15)) < 0.01, _
		b0.Freq & " " & b5.Freq & " " & b30.Freq)
	Check("banker's rounding like Python round()", EqMath.RoundEven(250.5) = 250 And EqMath.RoundEven(251.5) = 252 And EqMath.RoundEven(63.7) = 64, "")
End Sub

' --- phase 2: EQ/mixer/limiter/noise-gate edits, encodings, password ---------------------------

Private Sub TestPhase2Edits
	Dim s As DspState = Model.FactoryDefaults(0xF135)
	Edits.SetValue(s, "e2.10.gain", 3.04, True)
	Edits.SetValue(s, "e2.10.q", 99, True)
	Edits.SetValue(s, "e2.10.freq", 251.4, True)
	Dim a As EqBand = Model.GetOut(s, 2).Eq.Get(10)
	Dim b As EqBand = Model.GetOut(s, 3).Eq.Get(10)
	Check("EQ edit: rounded/clamped (3.0 dB, Q 15, 251 Hz) and mirrored to the partner with Link L/R", a.GainDb = 3 And a.Q = 15 And a.Freq = 251 _
		And b.GainDb = 3 And b.Freq = 251, a.GainDb & " " & a.Q & " " & a.Freq)
	Edits.SetValue(s, "ein.0.gain", -2, True)
	Dim ib As EqBand = s.InputEq.Get(0)
	Check("input EQ edit (never linked)", ib.GainDb = -2, "")
	Edits.SetValue(s, "e4.0.on", False, False)
	Dim off As EqBand = Model.GetOut(s, 4).Eq.Get(0)
	Dim offp As EqBand = Model.GetOut(s, 5).Eq.Get(0)
	Check("band on/off = bypass; not mirrored when Link is off", off.Bypass And offp.Bypass = False, "")
	Edits.SetValue(s, "x0.4", 150, True)
	Dim m0 As Int = Model.GetOut(s, 0).Mix.Get(4)
	Dim m1 As Int = Model.GetOut(s, 1).Mix.Get(4)
	Check("mixer cell clamped to 100 and never linked", m0 = 100 And m1 = 0, m0 & " " & m1)
	Edits.SetValue(s, "o6.lim.thr", -10.4, True)
	Edits.SetValue(s, "o6.lim.atk", 5.04, True)
	Edits.SetValue(s, "o6.lim.rel", 2000, True)
	Dim l7 As DspOutput = s.Outputs.Get(7)
	Check("limiter edits clamped (-10 dB, 5 ms, 990 ms) and linked", l7.Limiter.ThresholdDb = -10 And l7.Limiter.AttackMs = 5 And l7.Limiter.ReleaseMs = 990, "")
	Edits.SetValue(s, "ng.thr", -200, False)
	Edits.SetValue(s, "ng.on", True, False)
	Edits.SetValue(s, "src", 101, False)
	Check("noise gate -200 -> -120 and on; source 101 -> 100", s.NgThreshold = -120 And s.NgEnabled And s.SrcAtten = 100, "")
	Check("keys for dirty marks", Edits.KeyOf("e2.10.gain") = "eq/2/10" And Edits.KeyOf("ein.3.q") = "eq/in/3" And Edits.KeyOf("x4.1") = "mix/4" _
		And Edits.KeyOf("o6.lim.atk") = "limiter/6" And Edits.KeyOf("ng.thr") = "ng" And Edits.KeyOf("src") = "src_atten", "")
	Dim dev As DspState = Model.FactoryDefaults(0xF135)
	Dim keys As List
	keys.Initialize
	For Each c As DspChange In Model.Diff(dev, s)
		keys.Add(c.Key)
	Next
	Dim ks As String = Model.JoinList(keys, ",")
	Check("diff covers EQ, mixer, limiter, input EQ, noise gate, source", ks.Contains("eq/2/10") And ks.Contains("eq/3/10") And ks.Contains("mix/0") _
		And ks.Contains("limiter/6") And ks.Contains("limiter/7") And ks.Contains("eq/in/0") And ks.Contains("ng") And ks.Contains("src_atten"), ks)
	Check("only gains are guarded", GuardCount(dev, s) = 0, "")
	'encodings (PROTOCOL.md 4.11, 4.13, 4.9, 4.5)
	CheckHex("LIMIT_SET CH7 -10 dB atk 5 ms rel 80 ms = pst ch thr s16 atk*10 rel", _
		Model.SetLimiter(6, Model.NewLimiter(-10, 5, 80)).Payload, "00 06 F6 FF 32 00 50 00")
	CheckHex("MIXER_SET CH3 = out, n(8), 8 gains", Model.SetMix(2, Array(100, 0, 0, 0, 0, 0, 50, 0)).Payload, "02 08 64 00 00 00 00 00 32 00")
	CheckHex("NG_SET -120 dB off (bypass 1)", Model.SetNoiseGate(-120, False).Payload, "88 FF 01")
	CheckHex("EQ_IN_SET band 1 -2 dB", Model.SetEqBand(-1, 0, ib).Payload, "00 00 00 00 14 00 38 FF B0 01 00 00")
	'password
	CheckHex("PASSWORD_SET 000000 frame (capture)", Proto.Encode(0xF135, Proto.CMD_PASSWORD_SET, Model.PasswordPayload(Model.DEFAULT_PASSWORD)), _
		"55 FF 35 F1 06 00 08 00 30 30 30 30 30 30 00 00 E0 FE")
	Check("password reply decodes NUL- and space-padded", Model.DecodePassword(Proto.FromHex("31 32 33 34 00 00 00 00")) = "1234" _
		And Model.DecodePassword(Proto.FromHex("30 30 30 30 30 30 20 20")) = "000000", "")
	Check("password rules: 1-6 printable ASCII, no spaces", Model.CheckPassword("Ab3!x") = "" And Model.CheckPassword("") <> "" _
		And Model.CheckPassword("1234567") <> "" And Model.CheckPassword("12 34") <> "", "")
	Check("PASSWORD_SET is answered by ACK", Proto.ExpectedReply(Proto.CMD_PASSWORD_SET) = Proto.CMD_ACK, "")
End Sub

' --- Six Twelve (ProId 0xF137, 12 outputs; PROTOCOL.md 9) ------------------------------------

Private Sub TestSixTwelve
	Dim p As DspProfile = Model.ProfileFor(0xF137)
	Check("profiles: SixTen 0xF135 10 outputs, Six Twelve 0xF137 12 outputs, unknown refused", p.IsInitialized And p.Outputs = 12 And p.Inputs = 8 _
		And Model.ProfileFor(0xF135).Outputs = 10 And Model.IsKnownProId(0xF136) = False And Model.ProfileByOutputs(12).ProId = 0xF137, "")
	Dim s As DspState = Model.FactoryDefaults(0xF137)
	Dim sb As StringBuilder
	sb.Initialize
	For ch = 0 To s.Outputs.Size - 1
		If ch > 0 Then sb.Append("|")
		Dim o As DspOutput = s.Outputs.Get(ch)
		sb.Append(Model.JoinList(o.Mix, ","))
	Next
	Dim want As String = "100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100|100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100|100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100|0,0,100,0,0,0,100,0|0,0,0,100,0,0,0,100|0,0,100,0,0,0,100,0|0,0,0,100,0,0,0,100|100,0,0,0,0,0,100,0|0,100,0,0,0,0,0,100"
	Check("Six Twelve factory mixer matches the PC tool", sb.ToString = want, sb.ToString)
	Dim o7 As DspOutput = s.Outputs.Get(6)
	Dim o11 As DspOutput = s.Outputs.Get(10)
	Check("Six Twelve factory crossovers (CH7 HPF 5000 BW12 on, CH11 LPF 95 Hz LR24 on), 31 bands, validates", s.Outputs.Size = 12 _
		And o7.Hpf.Freq = 5000 And o7.Hpf.FType = 1 And o7.Hpf.Enabled And o7.Lpf.Enabled = False And o11.Lpf.Freq = 95 And o11.Lpf.FType = 3 _
		And o11.Lpf.Enabled And o11.Eq.Size = 31 And Model.Validate(s).Size = 0, Model.JoinList(Model.Validate(s), "; "))
	'12 x 8 mixer: MIXERS_MULTI_GET reply 1 + 12 x (1 + 8) = 109 bytes, MIXERS_SET for CH12
	Dim l As List
	l.Initialize
	l.Add(12)
	For ch = 0 To 11
		l.Add(8)
		For i = 0 To 7
			l.Add(IIf(i = ch Mod 8, 100, ch))
		Next
	Next
	Dim reply() As Byte = Proto.BytesOf(l)
	Dim d As DspState = Model.NewState(12)
	Dim e As String = Model.ApplyReply(d, Proto.CMD_MIXER_MULTI_GET, reply, 12, -1)
	Dim m12 As DspOutput = d.Outputs.Get(11)
	Dim v0 As Int = m12.Mix.Get(0)
	Dim v3 As Int = m12.Mix.Get(3)
	Check("12x8 mixer reply: 109 bytes decode into 12 rows of 8", reply.Length = 109 And e = "" And v3 = 100 And v0 = 11, e)
	Check("a 10-row mixer reply for a 12-channel model is an error", Model.ApplyReply(d, Proto.CMD_MIXER_MULTI_GET, Proto.SubBytes(reply, 0, 1), 12, -1) <> "", "")
	CheckHex("MIXERS_SET CH12 (out 11, 8 inputs)", Model.SetMix(11, m12.Mix).Payload, "0B 08 0B 0B 0B 64 0B 0B 0B 0B")
	CheckHex("GAIN_SET CH12 +3 dB to a Six Twelve (address 37 F1)", Proto.Encode(0xF137, Proto.CMD_GAIN_SET, Model.SetOutputGain(11, OutGain(3)).Payload), _
		"55 FF 37 F1 01 03 06 00 00 0B 2C 01 00 00 C8 FF")
	CheckHex("GAIN_MULTI_GET for 12 outputs (count byte 0C)", Proto.Encode(0xF137, Proto.CMD_GAIN_MULTI_GET, Proto.BytesOf(Array(0, 12))), _
		"55 FF 37 F1 02 02 02 00 00 0C F4 FF")
	'gain reply for 12
	Dim g As List
	g.Initialize
	g.AddAll(Array(0, 12))
	For ch = 0 To 11
		g.AddAll(Array(Bit.And(-100 * ch, 0xFF), Bit.And(Bit.ShiftRight(-100 * ch, 8), 0xFF), 0, 0))
	Next
	Dim e2 As String = Model.ApplyReply(d, Proto.CMD_GAIN_MULTI_GET, Proto.BytesOf(g), 12, -1)
	Dim g12 As DspOutput = d.Outputs.Get(11)
	Check("12-entry gain reply decodes (CH12 -11 dB)", e2 = "" And g12.GainDb = -11, e2)
	Check("a 10-entry reply on a Six Twelve is refused", Model.ApplyReply(d, Proto.CMD_GAIN_MULTI_GET, Proto.FromHex("00 0A" & RepeatHex("00 00 00 00 ", 10)), 12, -1).Contains("expected 12"), "")
	'mismatch: 10 vs 12 outputs
	Dim s10 As DspState = Model.FactoryDefaults(0xF135)
	Check("10-channel settings vs a 12-channel DSP: 'output count differs (12 vs 10)'", Model.SameShape(s, s10) = "output count differs (12 vs 10)" _
		And Edits.Changes(s, s10).Size = 0, Model.SameShape(s, s10))
	'JSON round trip of a 12-channel state, with 12 names
	Dim gen As JSONGenerator
	gen.Initialize(Model.ToJson(s, Edits.DefaultNames, Edits.DefaultInputNames))
	Dim jp As JSONParser
	jp.Initialize(gen.ToString)
	Dim back As DspState = Model.FromJson(jp.NextObject)
	Check("Six Twelve JSON round trip (12 outputs)", back.IsInitialized And back.Outputs.Size = 12 And Model.Diff(s, back).Size = 0, Model.LastError)
	'linked edits on CH11/12 and validation of all 12
	Dim t As DspState = Model.CopyState(s)
	Edits.SetValue(t, "o10.gain", -9, True)
	Edits.SetValue(t, "e11.4.gain", 2, True)
	Dim t11 As DspOutput = t.Outputs.Get(11)
	Dim tb As EqBand = Model.GetOut(t, 10).Eq.Get(4)
	Check("CH11/CH12 are an L/R pair (gain and EQ mirror)", t11.GainDb = -9 And tb.GainDb = 2, "")
	t11.DelayMs = 25
	Dim errs As String = Model.JoinList(Model.Validate(t), "; ")
	Check("validation covers CH12", errs.Contains("CH12 delay"), errs)
End Sub

Private Sub OutGain(G As Double) As DspOutput
	Dim o As DspOutput = Model.NewOutput
	o.GainDb = G
	Return o
End Sub

Private Sub RepeatHex(H As String, N As Int) As String
	Dim sb As StringBuilder
	sb.Initialize
	For i = 1 To N
		sb.Append(" ").Append(H)
	Next
	Return sb.ToString
End Sub

' --- genre presets (port of sixten/genres.py; tests/test_sim.py test_genre_presets_*) --------

Private Sub TestGenres
	Dim want As Map = CreateMap("Rock": 4.0, "Rap": 6.0, "Pop": 3.0, "Acoustic": 2.5)
	Dim sb As StringBuilder
	sb.Initialize
	Dim ok As Boolean = True
	For Each g As String In Genres.GenreNames
		Dim t As Double = Genres.TrimDb(Genres.Filters(g))
		Dim w As Double = want.Get(g)
		If t <> w Then ok = False
		sb.Append(g).Append(" ").Append(Model.FmtNum(t)).Append(" ")
	Next
	Check("genre trims: Rock 4, Rap 6, Pop 3, Acoustic 2.5 dB (largest boost rounded up to 0.5)", ok And Genres.GenreNames.Size = 4, sb.ToString)
	Dim c() As Double = Genres.CurveDb(Genres.Filters("Rap"))
	Dim mx As Double = -99
	For Each v As Double In c
		mx = Max(mx, v)
	Next
	Check("genre curve: 200 points, Rap peak 5.7568 dB (as the Python tool)", c.Length = 200 And Abs(mx - 5.7568) < 0.0005, Model.FmtNum(mx))
	Dim plan As List = Genres.DefaultPlan
	Dim p0() As Object = plan.Get(0)
	Dim p3() As Object = plan.Get(3)
	Check("default plan: memory 2 Rock .. memory 5 Acoustic; base is memory 1", plan.Size = 4 And p0(0) = 2 And p0(1) = "Rock" _
		And p3(0) = 5 And p3(1) = "Acoustic" And Genres.BASE_MEMORY = 1, "")
	'contents: tuning kept, existing input EQ kept, genre bands in free bands, gains trimmed
	For Each id As Int In Array As Int(0xF135, 0xF137)
		Dim base As DspState = Model.FactoryDefaults(id)
		Dim o0 As DspOutput = base.Outputs.Get(0)
		o0.GainDb = -4
		base.InputEq.Set(0, Model.NewBand(20, 8, 4.32, 0, False))
		base.InputEq.Set(1, Model.NewBand(25, 0, 4.32, 0, True)) 'bypassed: not free
		Dim r As Map = Genres.ApplyGenre(base, "Rock")
		Dim rs As DspState = r.Get("state")
		Dim ro As DspOutput = rs.Outputs.Get(0)
		Dim rl As DspOutput = rs.Outputs.Get(rs.Outputs.Size - 1)
		Dim bl As DspOutput = base.Outputs.Get(base.Outputs.Size - 1)
		Dim kept As EqBand = rs.InputEq.Get(0)
		Dim used As List = r.Get("bands")
		Dim freqs As StringBuilder
		freqs.Initialize
		For Each i As Int In used
			Dim nb As EqBand = rs.InputEq.Get(i)
			freqs.Append(nb.Freq).Append(",")
		Next
		Dim diffKeys As StringBuilder
		diffKeys.Initialize
		For Each ch As DspChange In Model.Diff(base, rs)
			If ch.Key.StartsWith("eq/in/") = False And ch.Key.StartsWith("gain/") = False Then diffKeys.Append(ch.Key).Append(" ")
		Next
		Check(Model.ProfileFor(id).Name & ": Rock = base + bands 2,3,4,5 (60/400/3000/10000 Hz), existing input EQ kept, all gains -4 dB, nothing else changed", _
			r.Get("ok") = True And ro.GainDb = -8 And rl.GainDb = bl.GainDb - 4 And kept.GainDb = 8 And kept.Freq = 20 _
			And freqs.ToString = "60,400,3000,10000," And Model.JoinList(used, ",") = "2,3,4,5" And diffKeys.Length = 0, freqs.ToString & " " & diffKeys.ToString)
	Next
	'refusals
	Dim full As DspState = Model.FactoryDefaults(0xF135)
	For i = 0 To 27
		Dim fb As EqBand = full.InputEq.Get(i)
		fb.GainDb = -1
	Next
	Dim r2 As Map = Genres.ApplyGenre(full, "Pop")
	Dim e2 As String = r2.Get("error")
	Check("refused when memory 1's input EQ has too few free bands", r2.Get("ok") = False And e2.Contains("only 3 unused bands"), e2)
	Dim low As DspState = Model.FactoryDefaults(0xF137)
	Dim lo As DspOutput = low.Outputs.Get(11)
	lo.GainDb = -58
	Dim r3 As Map = Genres.ApplyGenre(low, "Rap")
	Dim e3 As String = r3.Get("error")
	Check("refused when a trim would take a channel below -60 dB (CH12 at -58, Rap -6)", r3.Get("ok") = False And e3.Contains("below -60"), e3)
	Dim r4 As Map = Genres.ApplyGenre(low, "Polka")
	Check("unknown genre refused", r4.Get("ok") = False, "")
End Sub

Private Sub GuardCount(A As DspState, B As DspState) As Int
	Dim n As Int = 0
	For Each it As ChangeItem In Edits.Changes(A, B)
		If it.Guard <> "" Then n = n + 1
	Next
	Return n
End Sub

Private Sub CleanName(N As String) As String
	Dim d As DspDevice 'CleanPresetName needs no link
	d.Initialize(Null, "", Null)
	Return d.CleanPresetName(N, 4)
End Sub

Private Sub EmptyList As List
	Dim l As List
	l.Initialize
	Return l
End Sub

Private Sub EmptyBands As Byte()
	Dim b(8 * 31) As Byte
	Return b
End Sub
