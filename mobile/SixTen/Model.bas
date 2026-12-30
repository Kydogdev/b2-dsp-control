B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'Model - DSP state, reply decoders, set-command encoders, diff, validation, JSON and
'factory defaults. A port of sixten/model.py. Pure logic: no BLE, no UI, no files.
'
'Raw encodings follow PROTOCOL.md section 4. JSON uses human units (dB, ms, Hz, Q) and
'1-based channel numbers, format "sixten-settings/1", so files move between phone and PC.
'
'Parameter keys (used for the pending-edit queue and the diff):
'  master | gain/N | delay/N | hpf/N | lpf/N | limiter/N | mix/N | eq/N/B | eq/in/B | ng | src_atten
'with N = 0-based output channel and B = 0-based EQ band.

Sub Process_Globals
	Type DspFilter (Freq As Int, FType As Int, Enabled As Boolean)
	Type EqBand (Freq As Int, GainDb As Double, Q As Double, BType As Int, Bypass As Boolean)
	Type DspLimiter (ThresholdDb As Int, AttackMs As Double, ReleaseMs As Int)
	Type DspOutput (GainDb As Double, Mute As Boolean, Phase As Boolean, DelayMs As Double, DelayBypass As Boolean, _
		Hpf As DspFilter, Lpf As DspFilter, Limiter As DspLimiter, Eq As List, Mix As List)
	Type DspMaster (GainDb As Double, Mute As Boolean, Phase As Boolean)
	Type DevInfo (ProId As Int, Addr As Int, Firmware As String, DateStr As String)
	Type DspState (HasInfo As Boolean, Info As DevInfo, Master As DspMaster, Outputs As List, InputEq As List, _
		NgThreshold As Int, NgEnabled As Boolean, SrcAtten As Int, _
		PresetStartup As Int, PresetCurrent As Int, PresetValid As Int, PresetNames As Map, Voltage As Double)
	Type DspChange (Key As String, Cmd As Int, Payload() As Byte, Desc As String)
	'One row of the vendor app's devs_app.xml. The model always comes from the ProId in the
	'0x0003 reply (or, for an offline file, from its output count), never from a user choice.
	Type DspProfile (ProId As Int, Name As String, Outputs As Int, Inputs As Int, _
		Hfc() As Int, Htype() As Int, Hbp() As Int, Lfc() As Int, Ltype() As Int, Lbp() As Int, Site() As Int, Side() As Int)

	Public Const PST_LIVE As Int = 0
	Public Const FORMAT_ID As String = "sixten-settings/1"
	Public Const MAX_OUTPUTS As Int = 12 'the largest supported model (Six Twelve)
	Public Const N_BANDS As Int = 31
	Public Const N_INPUTS As Int = 8
	Public Const SPEED_OF_SOUND As Double = 343
	Public Const DEFAULT_PASSWORD As String = "000000" 'the DSP factory default

	Public FilterTypes As List
	Public InputNames As List
	Public EqFreqs As List
	Public PresetSlots As List 'memories 1..6 are slots 2..7
	Public LastError As String
	Private ParseErr As String
	Private Profiles As Map 'ProId -> DspProfile
End Sub

Public Sub Init
	If FilterTypes.IsInitialized Then Return
	FilterTypes = Array As String("BW6", "BW12", "BW18", "BW24", "BW36", "BW48", "BS12", "BS24", "BS36", "BS48", "LR12", "LR24", "LR36", "LR48")
	InputNames = Array As String("IN1", "IN2", "IN3", "IN4", "IN5", "IN6", "BT_L", "BT_R")
	EqFreqs = Array As Int(20, 25, 31, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800, _
		1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000)
	PresetSlots = Array As Int(2, 3, 4, 5, 6, 7)
End Sub

Public Sub FilterTypeName(T As Int) As String
	Init
	If T >= 0 And T < FilterTypes.Size Then Return FilterTypes.Get(T)
	Return "type" & T
End Sub

' --- constructors ---------------------------------------------------------------------

Public Sub NewFilter(Freq As Int, FType As Int, Enabled As Boolean) As DspFilter
	Dim f As DspFilter
	f.Initialize
	f.Freq = Freq
	f.FType = FType
	f.Enabled = Enabled
	Return f
End Sub

Public Sub NewBand(Freq As Int, GainDb As Double, Q As Double, BType As Int, Bypass As Boolean) As EqBand
	Dim b As EqBand
	b.Initialize
	b.Freq = Freq
	b.GainDb = GainDb
	b.Q = Q
	b.BType = BType
	b.Bypass = Bypass
	Return b
End Sub

Public Sub NewLimiter(Thr As Int, AttackMs As Double, ReleaseMs As Int) As DspLimiter
	Dim l As DspLimiter
	l.Initialize
	l.ThresholdDb = Thr
	l.AttackMs = AttackMs
	l.ReleaseMs = ReleaseMs
	Return l
End Sub

Public Sub NewOutput As DspOutput
	Dim o As DspOutput
	o.Initialize
	o.Hpf = NewFilter(20, 1, False)
	o.Lpf = NewFilter(20000, 1, False)
	o.Limiter = NewLimiter(0, 0.1, 1)
	o.Eq.Initialize
	o.Mix.Initialize
	Return o
End Sub

Public Sub NewMaster(GainDb As Double, Mute As Boolean, Phase As Boolean) As DspMaster
	Dim m As DspMaster
	m.Initialize
	m.GainDb = GainDb
	m.Mute = Mute
	m.Phase = Phase
	Return m
End Sub

Public Sub NewInfo(ProId As Int, Addr As Int, Firmware As String, DateStr As String) As DevInfo
	Dim i As DevInfo
	i.Initialize
	i.ProId = ProId
	i.Addr = Addr
	i.Firmware = Firmware
	i.DateStr = DateStr
	Return i
End Sub

'An empty state with NOut default outputs (no EQ bands or mixer rows yet).
Public Sub NewState(NOut As Int) As DspState
	Init
	Dim s As DspState
	s.Initialize
	s.HasInfo = False
	s.Info = NewInfo(0, 0, "?", "?")
	s.Master = NewMaster(0, False, False)
	s.Outputs.Initialize
	For i = 0 To NOut - 1
		s.Outputs.Add(NewOutput)
	Next
	s.InputEq.Initialize
	s.NgThreshold = -120
	s.NgEnabled = False
	s.SrcAtten = 0
	s.PresetNames.Initialize
	s.Voltage = -1
	Return s
End Sub

Public Sub CopyState(S As DspState) As DspState
	Dim c As DspState = NewState(0)
	c.HasInfo = S.HasInfo
	c.Info = NewInfo(S.Info.ProId, S.Info.Addr, S.Info.Firmware, S.Info.DateStr)
	c.Master = NewMaster(S.Master.GainDb, S.Master.Mute, S.Master.Phase)
	For Each o As DspOutput In S.Outputs
		Dim n As DspOutput = NewOutput
		n.GainDb = o.GainDb
		n.Mute = o.Mute
		n.Phase = o.Phase
		n.DelayMs = o.DelayMs
		n.DelayBypass = o.DelayBypass
		n.Hpf = NewFilter(o.Hpf.Freq, o.Hpf.FType, o.Hpf.Enabled)
		n.Lpf = NewFilter(o.Lpf.Freq, o.Lpf.FType, o.Lpf.Enabled)
		n.Limiter = NewLimiter(o.Limiter.ThresholdDb, o.Limiter.AttackMs, o.Limiter.ReleaseMs)
		n.Eq = CopyBands(o.Eq)
		For Each v As Int In o.Mix
			n.Mix.Add(v)
		Next
		c.Outputs.Add(n)
	Next
	c.InputEq = CopyBands(S.InputEq)
	c.NgThreshold = S.NgThreshold
	c.NgEnabled = S.NgEnabled
	c.SrcAtten = S.SrcAtten
	c.PresetStartup = S.PresetStartup
	c.PresetCurrent = S.PresetCurrent
	c.PresetValid = S.PresetValid
	For Each k As Int In S.PresetNames.Keys
		c.PresetNames.Put(k, S.PresetNames.Get(k))
	Next
	c.Voltage = S.Voltage
	Return c
End Sub

Private Sub CopyBands(L As List) As List
	Dim r As List
	r.Initialize
	For Each b As EqBand In L
		r.Add(NewBand(b.Freq, b.GainDb, b.Q, b.BType, b.Bypass))
	Next
	Return r
End Sub

Public Sub GetOut(S As DspState, Ch As Int) As DspOutput
	Return S.Outputs.Get(Ch)
End Sub

' --- raw encodings --------------------------------------------------------------------

Public Sub X100(V As Double) As Int
	Return Round(V * 100)
End Sub

Private Sub AddU16(L As List, V As Int)
	L.Add(Bit.And(V, 0xFF))
	L.Add(Bit.And(Bit.ShiftRight(V, 8), 0xFF))
End Sub

Private Sub AddBool(L As List, V As Boolean)
	If V Then L.Add(1) Else L.Add(0)
End Sub

Private Sub FilterRawTo(L As List, F As DspFilter)
	AddU16(L, F.Freq)
	L.Add(F.FType)
	AddBool(L, Not(F.Enabled)) 'bypass: 1 = filter off
End Sub

Private Sub BandRawTo(L As List, B As EqBand)
	AddU16(L, B.Freq)
	AddU16(L, X100(B.GainDb))
	AddU16(L, X100(B.Q))
	L.Add(B.BType)
	AddBool(L, B.Bypass)
End Sub

Private Sub LimiterRawTo(L As List, Lim As DspLimiter)
	AddU16(L, Lim.ThresholdDb)
	AddU16(L, Round(Lim.AttackMs * 10))
	AddU16(L, Lim.ReleaseMs)
End Sub

Private Sub NewList As List
	Dim l As List
	l.Initialize
	Return l
End Sub

' --- reply decoders (every field is bounds-checked; a short reply never crashes) ---------

'Applies the payload of one get reply to S. NOut = expected channel count, EqCh = the
'channel an EQ_MULTI_GET asked for. Returns "" or an error text.
Public Sub ApplyReply(S As DspState, Cmd As Int, P() As Byte, NOut As Int, EqCh As Int) As String
	Init
	Select Cmd
		Case Proto.CMD_DEV_INFO_GET
			If P.Length < 9 Then Return TooShort("DEV_INFO", P.Length, 9)
			S.Info = DecodeInfo(P)
			S.HasInfo = True
		Case Proto.CMD_PRESET_INFO_GET
			If P.Length < 4 Then Return TooShort("PRESET_INFO", P.Length, 4)
			S.PresetStartup = Proto.U8(P, 0)
			S.PresetCurrent = Proto.U8(P, 1)
			S.PresetValid = Proto.U16(P, 2)
		Case Proto.CMD_PRESET_NAME_MULTI_GET
			Dim names As Map = DecodePresetNames(P)
			If names.IsInitialized = False Then Return LastError
			S.PresetNames = names
		Case Proto.CMD_GAIN_MULTI_GET
			Dim e As String = CheckRows("GAIN_MULTI", P, 2, 4, NOut)
			If e <> "" Then Return e
			For i = 0 To NOut - 1
				Dim o As DspOutput = S.Outputs.Get(i)
				o.GainDb = Proto.S16(P, 2 + 4 * i) / 100
				o.Mute = Proto.U8(P, 4 + 4 * i) <> 0
				o.Phase = Proto.U8(P, 5 + 4 * i) <> 0
			Next
		Case Proto.CMD_DELAY_MULTI_GET
			Dim e As String = CheckRows("DELAY_MULTI", P, 2, 3, NOut)
			If e <> "" Then Return e
			For i = 0 To NOut - 1
				Dim o As DspOutput = S.Outputs.Get(i)
				o.DelayMs = Proto.U16(P, 2 + 3 * i) / 100
				o.DelayBypass = Proto.U8(P, 4 + 3 * i) <> 0
			Next
		Case Proto.CMD_HPF_MULTI_GET, Proto.CMD_LPF_MULTI_GET
			Dim e As String = CheckRows("HPF/LPF_MULTI", P, 2, 4, NOut)
			If e <> "" Then Return e
			For i = 0 To NOut - 1
				Dim o As DspOutput = S.Outputs.Get(i)
				Dim f As DspFilter = NewFilter(Proto.U16(P, 2 + 4 * i), Proto.U8(P, 4 + 4 * i), Proto.U8(P, 5 + 4 * i) = 0)
				If Cmd = Proto.CMD_HPF_MULTI_GET Then o.Hpf = f Else o.Lpf = f
			Next
		Case Proto.CMD_LIMIT_MULTI_GET
			Dim e As String = CheckRows("LIMIT_MULTI", P, 2, 6, NOut)
			If e <> "" Then Return e
			For i = 0 To NOut - 1
				Dim o As DspOutput = S.Outputs.Get(i)
				o.Limiter = NewLimiter(Proto.S16(P, 2 + 6 * i), Proto.U16(P, 4 + 6 * i) / 10, Proto.U16(P, 6 + 6 * i))
			Next
		Case Proto.CMD_MIXER_MULTI_GET
			If P.Length < 1 Then Return TooShort("MIXER_MULTI", 0, 1)
			Dim nOutGot As Int = Proto.U8(P, 0)
			If nOutGot <> NOut Then Return $"mixer: device returned ${nOutGot} entries, expected ${NOut}"$
			Dim off As Int = 1
			Dim rows As List = NewList
			For i = 0 To nOutGot - 1
				If P.Length < off + 1 Then Return TooShort("MIXER_MULTI", P.Length, off + 1)
				Dim nIn As Int = Proto.U8(P, off)
				If P.Length < off + 1 + nIn Then Return TooShort("MIXER_MULTI", P.Length, off + 1 + nIn)
				Dim row As List = NewList
				For j = 0 To nIn - 1
					row.Add(Proto.U8(P, off + 1 + j))
				Next
				rows.Add(row)
				off = off + 1 + nIn
			Next
			For i = 0 To NOut - 1
				Dim o As DspOutput = S.Outputs.Get(i)
				o.Mix = rows.Get(i)
			Next
		Case Proto.CMD_EQ_MULTI_GET, Proto.CMD_EQ_IN_MULTI_GET
			If P.Length < 4 Then Return TooShort("EQ_MULTI", P.Length, 4)
			Dim ch As Int = Proto.U8(P, 1)
			Dim nb As Int = Proto.U8(P, 2)
			If P.Length < 4 + 8 * nb Then Return TooShort("EQ_MULTI", P.Length, 4 + 8 * nb)
			If nb <> N_BANDS Then Return $"EQ: device returned ${nb} bands, expected ${N_BANDS}"$
			Dim bands As List = NewList
			For i = 0 To nb - 1
				Dim off As Int = 4 + 8 * i
				bands.Add(NewBand(Proto.U16(P, off), Proto.S16(P, off + 2) / 100, Proto.U16(P, off + 4) / 100, _
					Proto.U8(P, off + 6), Proto.U8(P, off + 7) <> 0))
			Next
			If Cmd = Proto.CMD_EQ_IN_MULTI_GET Then
				S.InputEq = bands
			Else
				If EqCh >= 0 And ch <> EqCh Then Return $"asked for CH${EqCh + 1} EQ, got CH${ch + 1}"$
				If ch >= S.Outputs.Size Then Return $"EQ reply for unknown channel ${ch + 1}"$
				Dim o As DspOutput = S.Outputs.Get(ch)
				o.Eq = bands
			End If
		Case Proto.CMD_MASTERVOL_GET
			If P.Length < 4 Then Return TooShort("MASTERVOL", P.Length, 4)
			S.Master = NewMaster(Proto.S16(P, 0) / 100, Proto.U8(P, 2) <> 0, Proto.U8(P, 3) <> 0)
		Case Proto.CMD_NG_GET
			If P.Length < 3 Then Return TooShort("NG", P.Length, 3)
			S.NgThreshold = Proto.S16(P, 0)
			S.NgEnabled = Proto.U8(P, 2) = 0
		Case Proto.CMD_SRC_ATTEN_GET
			If P.Length < 1 Then Return "SRC_ATTEN reply is empty"
			S.SrcAtten = Proto.U8(P, 0)
		Case Proto.CMD_VOLTAGE_GET
			If P.Length < 2 Then Return TooShort("VOLTAGE", P.Length, 2)
			S.Voltage = Proto.U16(P, 0) / 100
		Case Else
			Return "no decoder for " & Proto.CmdName(Cmd)
	End Select
	Return ""
End Sub

Private Sub TooShort(What As String, Got As Int, Need As Int) As String
	Return $"${What} reply too short: ${Got} < ${Need} bytes"$
End Sub

'Checks a "pst, n, n x record" multi reply.
Private Sub CheckRows(What As String, P() As Byte, Head As Int, Rec As Int, NOut As Int) As String
	If P.Length < Head Then Return TooShort(What, P.Length, Head)
	Dim n As Int = Proto.U8(P, 1)
	If P.Length < Head + Rec * n Then Return TooShort(What, P.Length, Head + Rec * n)
	If n <> NOut Then Return $"${What}: device returned ${n} entries, expected ${NOut}"$
	Return ""
End Sub

Public Sub DecodeInfo(P() As Byte) As DevInfo
	Return NewInfo(Proto.U16(P, 0), Proto.U8(P, 2), $"${Proto.U8(P, 3)}.${Proto.U8(P, 4)}.${Proto.U8(P, 5)}"$, _
		"20" & Pad2(Proto.U8(P, 6)) & "-" & Pad2(Proto.U8(P, 7)) & "-" & Pad2(Proto.U8(P, 8)))
End Sub

Private Sub Pad2(V As Int) As String
	If V < 10 Then Return "0" & V
	Return "" & V
End Sub

'count, then count x {idx, name}. The record size is derived from the length because the
'name width (20 or 22 bytes) is unconfirmed. Returns an uninitialized Map on error.
Public Sub DecodePresetNames(P() As Byte) As Map
	Dim names As Map
	If P.Length < 1 Then
		LastError = TooShort("PRESET_NAMES", 0, 1)
		Return names
	End If
	names.Initialize
	Dim n As Int = Proto.U8(P, 0)
	If n = 0 Then Return names
	Dim rec As Int = Floor((P.Length - 1) / n)
	If rec < 2 Then
		LastError = $"PRESET_NAMES record size ${rec} is too small"$
		Dim bad As Map
		Return bad
	End If
	For i = 0 To n - 1
		Dim off As Int = 1 + rec * i
		Dim idx As Int = Proto.U8(P, off)
		Dim nlen As Int = 0
		Do While nlen < rec - 1 And P(off + 1 + nlen) <> 0
			nlen = nlen + 1
		Loop
		names.Put(idx, BytesToString(P, off + 1, nlen, "UTF8").Trim)
	Next
	Return names
End Sub

' --- set commands -----------------------------------------------------------------------

Private Sub MakeChange(Key As String, Cmd As Int, Payload As List, Desc As String) As DspChange
	Dim c As DspChange
	c.Initialize
	c.Key = Key
	c.Cmd = Cmd
	c.Payload = Proto.BytesOf(Payload)
	c.Desc = Desc
	Return c
End Sub

Public Sub SetOutputGain(Ch As Int, O As DspOutput) As DspChange
	Dim l As List = NewList
	l.Add(PST_LIVE)
	l.Add(Ch)
	AddU16(l, X100(O.GainDb))
	AddBool(l, O.Mute)
	AddBool(l, O.Phase)
	Dim d As String = $"CH${Ch + 1} gain ${FmtDb(O.GainDb)}"$
	If O.Mute Then d = d & " MUTED"
	If O.Phase Then d = d & " phase 180"
	Return MakeChange("gain/" & Ch, Proto.CMD_GAIN_SET, l, d)
End Sub

Public Sub SetDelay(Ch As Int, O As DspOutput) As DspChange
	Dim l As List = NewList
	l.Add(PST_LIVE)
	l.Add(Ch)
	AddU16(l, X100(O.DelayMs))
	AddBool(l, O.DelayBypass)
	Return MakeChange("delay/" & Ch, Proto.CMD_DELAY_SET, l, $"CH${Ch + 1} delay ${FmtNum(O.DelayMs)} ms"$)
End Sub

'Kind = "hpf" or "lpf"
Public Sub SetFilter(Kind As String, Ch As Int, F As DspFilter) As DspChange
	Dim l As List = NewList
	l.Add(PST_LIVE)
	l.Add(Ch)
	FilterRawTo(l, F)
	Dim cmd As Int = Proto.CMD_LPF_SET
	If Kind = "hpf" Then cmd = Proto.CMD_HPF_SET
	Dim st As String = "off"
	If F.Enabled Then st = F.Freq & " Hz " & FilterTypeName(F.FType)
	Return MakeChange(Kind & "/" & Ch, cmd, l, $"CH${Ch + 1} ${Kind.ToUpperCase} ${st}"$)
End Sub

Public Sub SetLimiter(Ch As Int, Lim As DspLimiter) As DspChange
	Dim l As List = NewList
	l.Add(PST_LIVE)
	l.Add(Ch)
	LimiterRawTo(l, Lim)
	Return MakeChange("limiter/" & Ch, Proto.CMD_LIMIT_SET, l, _
		$"CH${Ch + 1} limiter ${Lim.ThresholdDb} dB atk ${FmtNum(Lim.AttackMs)} rel ${Lim.ReleaseMs}"$)
End Sub

'Ch = -1 means the input EQ.
Public Sub SetEqBand(Ch As Int, Band As Int, B As EqBand) As DspChange
	Dim l As List = NewList
	l.Add(PST_LIVE)
	l.Add(Max(Ch, 0))
	l.Add(Band)
	l.Add(0)
	BandRawTo(l, B)
	Dim cmd As Int = Proto.CMD_EQ_SET
	Dim where As String = "CH" & (Ch + 1)
	Dim key As String = "eq/" & Ch & "/" & Band
	If Ch < 0 Then
		cmd = Proto.CMD_EQ_IN_SET
		where = "Input"
		key = "eq/in/" & Band
	End If
	Dim st As String = $"${B.Freq} Hz ${FmtDb(B.GainDb)} Q ${FmtNum(B.Q)}"$
	If B.Bypass Then st = st & " bypassed"
	Return MakeChange(key, cmd, l, $"${where} EQ band ${Band + 1}: ${st}"$)
End Sub

Public Sub SetMix(Ch As Int, Gains As List) As DspChange
	Dim l As List = NewList
	l.Add(Ch)
	l.Add(Gains.Size)
	Dim sb As StringBuilder
	sb.Initialize
	For Each g As Int In Gains
		l.Add(g)
		If sb.Length > 0 Then sb.Append(", ")
		sb.Append(g)
	Next
	Return MakeChange("mix/" & Ch, Proto.CMD_MIXER_SET, l, $"CH${Ch + 1} mix [${sb.ToString}]"$)
End Sub

Public Sub SetMaster(M As DspMaster) As DspChange
	Dim l As List = NewList
	AddU16(l, X100(M.GainDb))
	AddBool(l, M.Mute)
	AddBool(l, M.Phase)
	Dim d As String = "Master " & FmtDb(M.GainDb)
	If M.Mute Then d = d & " MUTED"
	Return MakeChange("master", Proto.CMD_MASTERVOL_SET, l, d)
End Sub

Public Sub SetNoiseGate(Thr As Int, Enabled As Boolean) As DspChange
	Dim l As List = NewList
	AddU16(l, Thr)
	AddBool(l, Not(Enabled))
	Dim st As String = "off"
	If Enabled Then st = "on"
	Return MakeChange("ng", Proto.CMD_NG_SET, l, $"Noise gate ${Thr} dB ${st}"$)
End Sub

Public Sub SetSrcAtten(V As Int) As DspChange
	Dim l As List = NewList
	l.Add(V)
	Return MakeChange("src_atten", Proto.CMD_SRC_ATTEN_SET, l, "Source attenuation " & V)
End Sub

'The set command that would put parameter Key at its value in S. Comparing its payload
'with another state's tells whether the two agree on that parameter.
Public Sub ChangeFor(Key As String, S As DspState) As DspChange
	Dim parts() As String = Regex.Split("/", Key)
	Select parts(0)
		Case "master"
			Return SetMaster(S.Master)
		Case "ng"
			Return SetNoiseGate(S.NgThreshold, S.NgEnabled)
		Case "src_atten"
			Return SetSrcAtten(S.SrcAtten)
		Case "eq"
			Dim band As Int = parts(2)
			If parts(1) = "in" Then Return SetEqBand(-1, band, S.InputEq.Get(band))
			Dim ch As Int = parts(1)
			Dim o As DspOutput = S.Outputs.Get(ch)
			Return SetEqBand(ch, band, o.Eq.Get(band))
	End Select
	Dim ch As Int = parts(1)
	Dim o As DspOutput = S.Outputs.Get(ch)
	Select parts(0)
		Case "gain"
			Return SetOutputGain(ch, o)
		Case "delay"
			Return SetDelay(ch, o)
		Case "hpf"
			Return SetFilter("hpf", ch, o.Hpf)
		Case "lpf"
			Return SetFilter("lpf", ch, o.Lpf)
		Case "limiter"
			Return SetLimiter(ch, o.Limiter)
		Case "mix"
			Return SetMix(ch, o.Mix)
	End Select
	Dim none As DspChange
	Return none
End Sub

'Every parameter key in S, in the order the PC tool's diff uses.
Public Sub AllKeys(S As DspState) As List
	Dim keys As List = NewList
	keys.Add("master")
	For ch = 0 To S.Outputs.Size - 1
		Dim o As DspOutput = S.Outputs.Get(ch)
		keys.Add("gain/" & ch)
		keys.Add("delay/" & ch)
		keys.Add("hpf/" & ch)
		keys.Add("lpf/" & ch)
		keys.Add("limiter/" & ch)
		If o.Mix.Size > 0 Then keys.Add("mix/" & ch)
		For b = 0 To o.Eq.Size - 1
			keys.Add("eq/" & ch & "/" & b)
		Next
	Next
	For b = 0 To S.InputEq.Size - 1
		keys.Add("eq/in/" & b)
	Next
	keys.Add("ng")
	keys.Add("src_atten")
	Return keys
End Sub

'The changes needed to turn Cur into Nw, as small single-parameter sets (short frames are
'far less likely to be corrupted than 262-byte multi-sets). Call SameShape first.
Public Sub Diff(Cur As DspState, Nw As DspState) As List
	Dim out As List = NewList
	For Each k As String In AllKeys(Nw)
		Dim b As DspChange = ChangeFor(k, Nw)
		Dim a As DspChange = ChangeFor(k, Cur)
		If Proto.BytesEqual(a.Payload, b.Payload) = False Then out.Add(b)
	Next
	Return out
End Sub

'Why two states can't be diffed, or "" if they line up.
Public Sub SameShape(A As DspState, B As DspState) As String
	If A.Outputs.Size <> B.Outputs.Size Then Return $"output count differs (${A.Outputs.Size} vs ${B.Outputs.Size})"$
	For ch = 0 To A.Outputs.Size - 1
		Dim x As DspOutput = A.Outputs.Get(ch)
		Dim y As DspOutput = B.Outputs.Get(ch)
		If x.Eq.Size <> y.Eq.Size Then Return $"CH${ch + 1} EQ band count differs (${x.Eq.Size} vs ${y.Eq.Size})"$
		If x.Mix.Size <> y.Mix.Size Then Return $"CH${ch + 1} mixer input count differs (${x.Mix.Size} vs ${y.Mix.Size})"$
	Next
	If A.InputEq.Size <> B.InputEq.Size Then Return "input EQ band count differs"
	Return ""
End Sub

'"eq/3" for EQ band keys (one multi-get per channel), else the parameter kind.
Public Sub GroupOf(Key As String) As String
	Dim parts() As String = Regex.Split("/", Key)
	If parts(0) = "eq" Then Return "eq/" & parts(1)
	Return parts(0)
End Sub

'Gain jumps over 6 dB and unmutes are never auto-applied. Returns "" or the reason.
Public Sub GuardFor(Key As String, Cur As DspState, Nw As DspState) As String
	Dim g0, g1 As Double
	Dim m0, m1 As Boolean
	If Key = "master" Then
		g0 = Cur.Master.GainDb
		g1 = Nw.Master.GainDb
		m0 = Cur.Master.Mute
		m1 = Nw.Master.Mute
	Else If Key.StartsWith("gain/") Then
		Dim ch As Int = Key.SubString(5)
		Dim a As DspOutput = Cur.Outputs.Get(ch)
		Dim b As DspOutput = Nw.Outputs.Get(ch)
		g0 = a.GainDb
		g1 = b.GainDb
		m0 = a.Mute
		m1 = b.Mute
	Else
		Return ""
	End If
	If g1 - g0 > 6.001 Then Return FmtDb(g1 - g0) & " jump"
	If m0 And Not(m1) Then Return "unmute"
	Return ""
End Sub

' --- validation -------------------------------------------------------------------------

'Range checks taken from the old app's UI limits (PROTOCOL.md section 4).
Public Sub Validate(S As DspState) As List
	Init
	Dim errs As List = NewList
	Rng(errs, "Master gain dB", S.Master.GainDb, -60, 6)
	For ch = 1 To S.Outputs.Size
		Dim o As DspOutput = S.Outputs.Get(ch - 1)
		Rng(errs, $"CH${ch} gain dB"$, o.GainDb, -60, 6)
		Rng(errs, $"CH${ch} delay ms"$, o.DelayMs, 0, 20)
		Rng(errs, $"CH${ch} hpf Hz"$, o.Hpf.Freq, 20, 20000)
		Rng(errs, $"CH${ch} hpf type"$, o.Hpf.FType, 0, FilterTypes.Size - 1)
		Rng(errs, $"CH${ch} lpf Hz"$, o.Lpf.Freq, 20, 20000)
		Rng(errs, $"CH${ch} lpf type"$, o.Lpf.FType, 0, FilterTypes.Size - 1)
		If o.Hpf.Enabled And o.Lpf.Enabled And o.Hpf.Freq > o.Lpf.Freq Then
			errs.Add($"CH${ch} HPF ${o.Hpf.Freq} Hz is above LPF ${o.Lpf.Freq} Hz"$)
		End If
		Rng(errs, $"CH${ch} limiter dB"$, o.Limiter.ThresholdDb, -60, 6)
		Rng(errs, $"CH${ch} limiter attack ms"$, o.Limiter.AttackMs, 0, 200)
		Rng(errs, $"CH${ch} limiter release ms"$, o.Limiter.ReleaseMs, 0, 990)
		For i = 0 To o.Mix.Size - 1
			Dim nm As String = i
			If i < InputNames.Size Then nm = InputNames.Get(i)
			Rng(errs, $"CH${ch} mix ${nm}"$, o.Mix.Get(i), 0, 100)
		Next
		For i = 0 To o.Eq.Size - 1
			CheckBand(errs, $"CH${ch} EQ${i + 1}"$, o.Eq.Get(i))
		Next
	Next
	For i = 0 To S.InputEq.Size - 1
		CheckBand(errs, $"Input EQ${i + 1}"$, S.InputEq.Get(i))
	Next
	Rng(errs, "Noise gate dB", S.NgThreshold, -120, -60)
	Rng(errs, "Source attenuation", S.SrcAtten, 0, 100)
	Return errs
End Sub

Private Sub CheckBand(Errs As List, What As String, B As EqBand)
	Rng(Errs, What & " Hz", B.Freq, 20, 20000)
	Rng(Errs, What & " gain dB", B.GainDb, -15, 15)
	Rng(Errs, What & " Q", B.Q, 0.3, 15)
End Sub

Private Sub Rng(Errs As List, What As String, V As Double, Lo As Double, Hi As Double)
	If V < Lo - 0.000001 Or V > Hi + 0.000001 Then Errs.Add($"${What} = ${FmtNum(V)} is outside ${FmtNum(Lo)}..${FmtNum(Hi)}"$)
End Sub

' --- formatting --------------------------------------------------------------------------

'Like Python's "{:g}" for the 2-decimal values the DSP uses.
Public Sub FmtNum(V As Double) As String
	Return NumberFormat2(V, 1, 2, 0, False)
End Sub

Public Sub FmtDb(V As Double) As String
	If V >= 0 Then Return "+" & FmtNum(V) & " dB"
	Return FmtNum(V) & " dB"
End Sub

' --- JSON (format sixten-settings/1, identical to the PC tool) ---------------------------

'Names / InputNames = friendly names written as "channel_names" / "input_names" (the PC tool
'stores them the same way), or Null to leave them out.
Public Sub ToJson(S As DspState, Names As List, InputNames2 As List) As Map
	Init
	Dim d As Map
	d.Initialize
	d.Put("format", FORMAT_ID)
	If S.HasInfo Then
		d.Put("device", CreateMap("proid": "0x" & Proto.Hex4(S.Info.ProId), "firmware": S.Info.Firmware, "date": S.Info.DateStr))
	End If
	d.Put("master", CreateMap("gain_db": S.Master.GainDb, "mute": S.Master.Mute, "phase_inverted": S.Master.Phase))
	Dim outs As List = NewList
	For i = 0 To S.Outputs.Size - 1
		Dim o As DspOutput = S.Outputs.Get(i)
		Dim om As Map
		om.Initialize
		om.Put("ch", i + 1)
		om.Put("gain_db", o.GainDb)
		om.Put("mute", o.Mute)
		om.Put("phase_inverted", o.Phase)
		om.Put("delay_ms", o.DelayMs)
		om.Put("delay_bypass", o.DelayBypass)
		om.Put("hpf", FilterJson(o.Hpf))
		om.Put("lpf", FilterJson(o.Lpf))
		om.Put("limiter", CreateMap("threshold_db": o.Limiter.ThresholdDb, "attack_ms": o.Limiter.AttackMs, "release_ms": o.Limiter.ReleaseMs))
		Dim mix As Map
		mix.Initialize
		For j = 0 To o.Mix.Size - 1
			Dim k As String = j
			If j < InputNames.Size Then k = InputNames.Get(j)
			mix.Put(k, o.Mix.Get(j))
		Next
		om.Put("mix", mix)
		om.Put("eq", BandsJson(o.Eq))
		outs.Add(om)
	Next
	d.Put("outputs", outs)
	d.Put("input_eq", BandsJson(S.InputEq))
	d.Put("noise_gate", CreateMap("enabled": S.NgEnabled, "threshold_db": S.NgThreshold))
	d.Put("source_atten", S.SrcAtten)
	Dim pn As Map
	pn.Initialize
	For Each pk As Int In SortedIntKeys(S.PresetNames)
		pn.Put("" & pk, S.PresetNames.Get(pk))
	Next
	d.Put("presets", CreateMap("current": S.PresetCurrent, "startup": S.PresetStartup, "names": pn))
	If Names <> Null And Names.IsInitialized Then d.Put("channel_names", Names)
	If InputNames2 <> Null And InputNames2.IsInitialized Then d.Put("input_names", InputNames2)
	Return d
End Sub

Private Sub SortedIntKeys(M As Map) As List
	Dim l As List = NewList
	For Each k As Int In M.Keys
		l.Add(k)
	Next
	l.Sort(True)
	Return l
End Sub

Private Sub FilterJson(F As DspFilter) As Map
	Dim t As Object = F.FType
	If F.FType >= 0 And F.FType < FilterTypes.Size Then t = FilterTypes.Get(F.FType)
	Return CreateMap("enabled": F.Enabled, "freq": F.Freq, "type": t)
End Sub

Private Sub BandsJson(Bands As List) As List
	Dim l As List = NewList
	For Each b As EqBand In Bands
		Dim m As Map = CreateMap("freq": b.Freq, "gain_db": b.GainDb, "q": b.Q)
		If b.BType <> 0 Then m.Put("type", b.BType)
		If b.Bypass Then m.Put("bypass", True)
		l.Add(m)
	Next
	Return l
End Sub

'Parses a sixten-settings/1 map. On error returns an uninitialized DspState and sets LastError.
Public Sub FromJson(D As Map) As DspState
	Init
	Dim bad As DspState
	ParseErr = ""
	Try
		Dim fmt As String = D.GetDefault("format", "")
		If fmt <> FORMAT_ID Then
			LastError = "not a SixTen settings file (missing " & QUOTE & "format" & QUOTE & ": " & QUOTE & FORMAT_ID & QUOTE & ")"
			Return bad
		End If
		Dim s As DspState = NewState(0)
		If D.ContainsKey("device") Then
			Dim dev As Map = D.Get("device")
			Dim pid As String = dev.Get("proid")
			If pid.ToLowerCase.StartsWith("0x") Then pid = pid.SubString(2)
			s.Info = NewInfo(Bit.ParseInt(pid, 16), 0, dev.GetDefault("firmware", "?"), dev.GetDefault("date", "?"))
			s.HasInfo = True
		End If
		Dim m As Map = D.Get("master")
		s.Master = NewMaster(Num(m, "gain_db"), Bool(m, "mute"), BoolDef(m, "phase_inverted", False))
		Dim outs As List = D.Get("outputs")
		For ch = 1 To outs.Size
			Dim om As Map = FindOutput(outs, ch)
			If om.IsInitialized = False Then
				LastError = "outputs: channel " & ch & " is missing"
				Return bad
			End If
			Dim o As DspOutput = NewOutput
			o.GainDb = Num(om, "gain_db")
			o.Mute = Bool(om, "mute")
			o.Phase = Bool(om, "phase_inverted")
			o.DelayMs = Num(om, "delay_ms")
			o.DelayBypass = BoolDef(om, "delay_bypass", False)
			o.Hpf = FilterFrom(om.Get("hpf"))
			o.Lpf = FilterFrom(om.Get("lpf"))
			Dim lim As Map = om.Get("limiter")
			o.Limiter = NewLimiter(Num(lim, "threshold_db"), Num(lim, "attack_ms"), Num(lim, "release_ms"))
			o.Mix = MixFrom(om.Get("mix"))
			o.Eq = BandsFrom(om.Get("eq"))
			s.Outputs.Add(o)
		Next
		s.InputEq = BandsFrom(D.Get("input_eq"))
		Dim ng As Map = D.Get("noise_gate")
		s.NgThreshold = Num(ng, "threshold_db")
		s.NgEnabled = Bool(ng, "enabled")
		s.SrcAtten = ToNum(D.Get("source_atten"), "source_atten")
		If D.ContainsKey("presets") Then
			Dim pr As Map = D.Get("presets")
			s.PresetCurrent = pr.GetDefault("current", 0)
			s.PresetStartup = pr.GetDefault("startup", 0)
			If pr.ContainsKey("names") Then
				Dim nm As Map = pr.Get("names")
				For Each k As String In nm.Keys
					If IsNumber(k) Then s.PresetNames.Put(k.As(Int), nm.Get(k))
				Next
			End If
		End If
		If ParseErr <> "" Then
			LastError = ParseErr
			Return bad
		End If
		LastError = ""
		Return s
	Catch
		LastError = "settings not understood: " & LastException.Message
		If ParseErr <> "" Then LastError = ParseErr
		Return bad
	End Try
End Sub

Private Sub FindOutput(Outs As List, Ch As Int) As Map
	For Each om As Map In Outs
		If om.ContainsKey("ch") And ToNum(om.Get("ch"), "ch") = Ch Then Return om
	Next
	Dim none As Map
	Return none
End Sub

Private Sub FilterFrom(F As Map) As DspFilter
	Dim t As Object = F.Get("type")
	Dim ti As Int = 1
	If t Is String Then
		Dim ts As String = t
		ti = FilterTypes.IndexOf(ts.ToUpperCase)
		If ti < 0 Then
			Fail("unknown filter type " & ts & "; use one of " & JoinList(FilterTypes, ", "))
			ti = 1
		End If
	Else
		ti = ToNum(t, "type")
	End If
	Return NewFilter(Num(F, "freq"), ti, Bool(F, "enabled"))
End Sub

Private Sub MixFrom(Mx As Object) As List
	Dim l As List = NewList
	If Mx Is List Then
		Dim ml As List = Mx
		For Each v As Object In ml
			Dim iv As Int = ToNum(v, "mix")
			l.Add(iv)
		Next
		Return l
	End If
	Dim m As Map = Mx
	'look the inputs up by name (JSON maps are unordered on some platforms)
	Dim allNamed As Boolean = m.Size <= InputNames.Size
	For i = 0 To Min(m.Size, InputNames.Size) - 1
		If m.ContainsKey(InputNames.Get(i)) = False Then allNamed = False
	Next
	If allNamed Then
		For i = 0 To m.Size - 1
			Dim iv As Int = ToNum(m.Get(InputNames.Get(i)), "mix")
			l.Add(iv)
		Next
	Else
		For Each k As String In m.Keys
			Dim iv As Int = ToNum(m.Get(k), "mix")
			l.Add(iv)
		Next
	End If
	Return l
End Sub

Private Sub BandsFrom(L As List) As List
	Dim r As List = NewList
	For Each b As Map In L
		Dim bt As Int = 0
		If b.ContainsKey("type") Then bt = ToNum(b.Get("type"), "type")
		r.Add(NewBand(Num(b, "freq"), Num(b, "gain_db"), Num(b, "q"), bt, BoolDef(b, "bypass", False)))
	Next
	Return r
End Sub

Private Sub Fail(Msg As String)
	If ParseErr = "" Then ParseErr = Msg
End Sub

Private Sub Num(M As Map, Key As String) As Double
	If M.ContainsKey(Key) = False Then
		Fail("missing value: " & Key)
		Return 0
	End If
	Return ToNum(M.Get(Key), Key)
End Sub

Private Sub ToNum(O As Object, Key As String) As Double
	If O = Null Then
		Fail("missing value: " & Key)
		Return 0
	End If
	If IsNumber(O) = False Then
		Fail("not a number: " & Key & " = " & O)
		Return 0
	End If
	Return O
End Sub

Private Sub Bool(M As Map, Key As String) As Boolean
	If M.ContainsKey(Key) = False Then
		Fail("missing value: " & Key)
		Return False
	End If
	Return ToBool(M.Get(Key))
End Sub

Private Sub BoolDef(M As Map, Key As String, Def As Boolean) As Boolean
	If M.ContainsKey(Key) = False Then Return Def
	Return ToBool(M.Get(Key))
End Sub

Private Sub ToBool(O As Object) As Boolean
	If O Is Boolean Then Return O
	If O <> Null And IsNumber(O) Then
		Dim d As Double = O
		Return d <> 0
	End If
	Dim s As String = O
	Return s.ToLowerCase = "true"
End Sub

Public Sub JoinList(L As List, Sep As String) As String
	Dim sb As StringBuilder
	sb.Initialize
	For i = 0 To L.Size - 1
		If i > 0 Then sb.Append(Sep)
		sb.Append(L.Get(i))
	Next
	Return sb.ToString
End Sub

' --- DSP password -------------------------------------------------------------------------------
'The DSP doesn't enforce it (0x0005 returns it to anyone, every command works without it); only
'the vendor app checks it, locally. Factory default "000000".

'"" if acceptable, else why not: 1-6 printable ASCII characters (33..126), no spaces.
Public Sub CheckPassword(Pw As String) As String
	If Pw.Length < 1 Or Pw.Length > 6 Then Return "the password must be 1 to 6 characters"
	For i = 0 To Pw.Length - 1
		Dim c As Int = Asc(Pw.CharAt(i))
		If c < 33 Or c > 126 Then Return "use only letters, digits and symbols (no spaces or accents)"
	Next
	Return ""
End Sub

'PASSWORD_SET payload: the ASCII password zero-padded to 8 bytes.
Public Sub PasswordPayload(Pw As String) As Byte()
	Dim b(8) As Byte
	Dim a() As Byte = Pw.GetBytes("ASCII")
	For i = 0 To Min(8, a.Length) - 1
		b(i) = a(i)
	Next
	Return b
End Sub

'PASSWORD_GET reply: 8 bytes, NUL (or space) padded.
Public Sub DecodePassword(P() As Byte) As String
	Dim n As Int = 0
	Do While n < Min(8, P.Length) And P(n) <> 0
		n = n + 1
	Loop
	Return BytesToString(P, 0, n, "ISO-8859-1").Trim
End Sub

' --- time alignment ----------------------------------------------------------------------

'Delay each channel so every speaker's sound reaches the listener together: the farthest
'speaker gets 0 ms, nearer ones wait (d_max - d) / c. Distances in metres; a negative
'distance means "unknown" and gives -1 in the result.
Public Sub AlignDelays(DistM As List) As List
	Dim far As Double = -1
	For Each d As Double In DistM
		If d > far Then far = d
	Next
	Dim r As List = NewList
	For Each d As Double In DistM
		If d < 0 Then
			r.Add(-1)
		Else
			r.Add(Round2((far - d) / SPEED_OF_SOUND * 1000, 2))
		End If
	Next
	Return r
End Sub

' --- models and factory defaults (devs_app.xml rows, PROTOCOL.md 5.3 and 9; sixten/model.py) ---

Private Sub InitProfiles
	If Profiles.IsInitialized Then Return
	Profiles.Initialize
	'SixTen, vendor app 1.0.7 and 1.2.4
	AddProfile(0xF135, "SixTen", 8, _
		Array As Int(2200, 2200, 600, 600, 20, 20, 20, 20, 20, 25), Array As Int(1, 1, 0, 0, 0, 0, 1, 1, 1, 0), _
		Array As Int(0, 0, 0, 0, 1, 1, 1, 1, 1, 0), _
		Array As Int(20000, 20000, 1500, 1500, 500, 500, 20000, 20000, 20000, 100), Array As Int(1, 1, 1, 1, 1, 1, 1, 1, 1, 3), _
		Array As Int(1, 1, 0, 0, 0, 0, 1, 1, 1, 0), _
		Array As Int(0, 0, 0, 0, 0, 0, 1, 1, 2, 3), Array As Int(1, 2, 1, 2, 1, 2, 1, 2, 3, 3))
	'Six Twelve, vendor app 1.2.4 (com.dsp.sixten)
	AddProfile(0xF137, "Six Twelve", 8, _
		Array As Int(5000, 5000, 600, 600, 20, 20, 5000, 5000, 20, 20, 20, 20), Array As Int(1, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0), _
		Array As Int(0, 0, 0, 0, 1, 1, 0, 0, 1, 1, 1, 1), _
		Array As Int(20000, 20000, 1500, 1500, 500, 500, 20000, 20000, 500, 500, 95, 95), Array As Int(1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 3, 3), _
		Array As Int(1, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0), _
		Array As Int(0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 3, 3), Array As Int(1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2))
End Sub

Private Sub AddProfile(ProId As Int, Name As String, Inputs As Int, Hfc() As Int, Htype() As Int, Hbp() As Int, _
		Lfc() As Int, Ltype() As Int, Lbp() As Int, Site() As Int, Side() As Int)
	Dim p As DspProfile
	p.Initialize
	p.ProId = ProId
	p.Name = Name
	p.Outputs = Site.Length
	p.Inputs = Inputs
	p.Hfc = Hfc
	p.Htype = Htype
	p.Hbp = Hbp
	p.Lfc = Lfc
	p.Ltype = Ltype
	p.Lbp = Lbp
	p.Site = Site
	p.Side = Side
	Profiles.Put(ProId, p)
End Sub

'The supported models, SixTen first.
Public Sub AllProfiles As List
	InitProfiles
	Dim l As List
	l.Initialize
	l.Add(Profiles.Get(0xF135))
	l.Add(Profiles.Get(0xF137))
	Return l
End Sub

'The profile of a ProId; uninitialized for an unknown device (which stays refused for writes).
Public Sub ProfileFor(ProId As Int) As DspProfile
	InitProfiles
	If Profiles.ContainsKey(ProId) Then Return Profiles.Get(ProId)
	Dim none As DspProfile
	Return none
End Sub

Public Sub IsKnownProId(ProId As Int) As Boolean
	Return ProfileFor(ProId).IsInitialized
End Sub

'The model with this many outputs (for offline files); uninitialized if none.
Public Sub ProfileByOutputs(N As Int) As DspProfile
	InitProfiles
	For Each p As DspProfile In Profiles.Values
		If p.Outputs = N Then Return p
	Next
	Dim none As DspProfile
	Return none
End Sub

'"SixTen" / "Six Twelve" / "12-channel DSP" for a state (by its output count).
Public Sub ModelName(N As Int) As String
	Dim p As DspProfile = ProfileByOutputs(N)
	If p.IsInitialized Then Return p.Name
	Return N & "-channel DSP"
End Sub

'Factory site of an output (0 front, 1 rear, 2 centre, 3 sub) for a model with N outputs, or -1.
Public Sub SiteOf(N As Int, Ch As Int) As Int
	Dim p As DspProfile = ProfileByOutputs(N)
	If p.IsInitialized = False Or Ch >= p.Outputs Then Return -1
	Return p.Site(Ch)
End Sub

'The vendor app's "mix default" (CCommon.SetMixDefault) for input groups In0-In5 (analog)
'and In6-In7 (Bluetooth), from an output's site and side (sixten/model.py _default_mix).
Public Sub DefaultMix(Site As Int, Side As Int) As List
	Dim mix(8) As Int
	Dim analog() As Int = Array As Int(0, 1, 2, 3, 4, 5)
	Dim bt() As Int = Array As Int(6, 7)
	For gi = 0 To 1
		Dim grp() As Int = analog
		If gi = 1 Then grp = bt
		If Site = 0 Or (Site = 3 And Side <> 3) Then
			mix(grp(Side - 1)) = 100
		Else If Site = 1 Then
			If grp.Length >= 4 Then
				mix(grp(2 + Side - 1)) = 100
			Else
				mix(grp(Side - 1)) = 100
			End If
		Else If Site = 2 Then
			mix(grp(0)) = 50
			mix(grp(1)) = 50
		Else
			mix(grp(0)) = 100
			mix(grp(1)) = 100
		End If
	Next
	Dim l As List = NewList
	For Each v As Int In mix
		l.Add(v)
	Next
	Return l
End Sub

'Factory settings of a model (sixten/model.py factory_defaults). Unknown ProIds get the SixTen's.
Public Sub FactoryDefaults(ProId As Int) As DspState
	Init
	Dim p As DspProfile = ProfileFor(ProId)
	If p.IsInitialized = False Then p = ProfileFor(0xF135)
	Dim s As DspState = NewState(0)
	For ch = 0 To p.Outputs - 1
		Dim o As DspOutput = NewOutput
		o.Hpf = NewFilter(p.Hfc(ch), p.Htype(ch), p.Hbp(ch) = 0)
		o.Lpf = NewFilter(p.Lfc(ch), p.Ltype(ch), p.Lbp(ch) = 0)
		o.Limiter = NewLimiter(0, 0.1, 1)
		o.Eq = FlatBands
		o.Mix = DefaultMix(p.Site(ch), p.Side(ch))
		s.Outputs.Add(o)
	Next
	s.InputEq = FlatBands
	s.NgThreshold = -120
	s.NgEnabled = False
	Return s
End Sub

Private Sub FlatBands As List
	Dim l As List = NewList
	For Each f As Int In EqFreqs
		l.Add(NewBand(f, 0, 4.32, 0, False))
	Next
	Return l
End Sub
