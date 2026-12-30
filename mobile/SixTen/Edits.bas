B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'Edits - draft editing helpers used by the UI (pure logic, so the self tests cover them).
'
'Paths into a DspState:
'  m.gain  m.mute                                   master
'  oN.gain  oN.mute  oN.phase  oN.delay             output N (0-based)
'  oN.hpf.on|freq|type   oN.lpf.on|freq|type        crossover
'  oN.lim.thr|atk|rel                               limiter (dB, ms, ms)
'  eN.B.freq|gain|q|on    ein.B....                 EQ band B of output N / of the input EQ
'  xN.I                                             mixer: input I into output N (0..100)
'  ng.on  ng.thr  src                               noise gate, source attenuation
'With Link L/R on, gain, mute, crossovers, limiters and EQ are copied to the channel's partner
'(1+2, 3+4, ...), as in the PC GUI. Delay, phase and the mixer are never linked.

Sub Process_Globals
	Type ChangeItem (Key As String, Desc As String, Guard As String)
End Sub

'Output channel of an o/e/x path (-1 for master, input EQ and globals).
Public Sub ChannelOf(Path As String) As Int
	Dim head As String = Head1(Path)
	If head.Length < 2 Then Return -1
	Dim c As String = head.SubString(1)
	If IsNumber(c) = False Then Return -1
	If head.StartsWith("o") Or head.StartsWith("e") Or head.StartsWith("x") Then Return c
	Return -1
End Sub

Private Sub Head1(Path As String) As String
	Dim i As Int = Path.IndexOf(".")
	If i < 0 Then Return Path
	Return Path.SubString2(0, i)
End Sub

'The part after the first dot ("oN.hpf.freq" -> "hpf.freq", "e3.10.gain" -> "10.gain").
Public Sub FieldOf(Path As String) As String
	Dim i As Int = Path.IndexOf(".")
	If i < 0 Then Return ""
	Return Path.SubString(i + 1)
End Sub

Private Sub LastPart(Path As String) As String
	Return Path.SubString(Path.LastIndexOf(".") + 1)
End Sub

Public Sub IsEqPath(Path As String) As Boolean
	Return Path.StartsWith("e") And Path.Contains(".")
End Sub

'The EQ band list an e-path points into.
Public Sub BandsOf(S As DspState, Path As String) As List
	If Path.StartsWith("ein.") Then Return S.InputEq
	Dim o As DspOutput = S.Outputs.Get(ChannelOf(Path))
	Return o.Eq
End Sub

Public Sub BandOf(S As DspState, Path As String) As EqBand
	Dim parts() As String = Regex.Split("\.", Path)
	Return BandsOf(S, Path).Get(parts(1))
End Sub

Public Sub GetValue(S As DspState, Path As String) As Object
	Select Path
		Case "m.gain"
			Return S.Master.GainDb
		Case "m.mute"
			Return S.Master.Mute
		Case "ng.on"
			Return S.NgEnabled
		Case "ng.thr"
			Return S.NgThreshold
		Case "src"
			Return S.SrcAtten
	End Select
	If IsEqPath(Path) Then
		Dim b As EqBand = BandOf(S, Path)
		Select LastPart(Path)
			Case "freq"
				Return b.Freq
			Case "gain"
				Return b.GainDb
			Case "q"
				Return b.Q
			Case "on"
				Return Not(b.Bypass)
		End Select
		Return Null
	End If
	If Path.StartsWith("x") Then
		Dim ox As DspOutput = S.Outputs.Get(ChannelOf(Path))
		Return ox.Mix.Get(FieldOf(Path))
	End If
	Dim o As DspOutput = S.Outputs.Get(ChannelOf(Path))
	Select FieldOf(Path)
		Case "gain"
			Return o.GainDb
		Case "mute"
			Return o.Mute
		Case "phase"
			Return o.Phase
		Case "delay"
			Return o.DelayMs
		Case "hpf.on"
			Return o.Hpf.Enabled
		Case "hpf.freq"
			Return o.Hpf.Freq
		Case "hpf.type"
			Return o.Hpf.FType
		Case "lpf.on"
			Return o.Lpf.Enabled
		Case "lpf.freq"
			Return o.Lpf.Freq
		Case "lpf.type"
			Return o.Lpf.FType
		Case "lim.thr"
			Return o.Limiter.ThresholdDb
		Case "lim.atk"
			Return o.Limiter.AttackMs
		Case "lim.rel"
			Return o.Limiter.ReleaseMs
	End Select
	Return Null
End Sub

'The value kind of a path, for clamping: gain, delay, freq, type, eqgain, q, mix, thr, atk,
'rel, ngthr, src or bool.
Public Sub KindOf(Path As String) As String
	If Path = "m.gain" Then Return "gain"
	If Path = "ng.thr" Then Return "ngthr"
	If Path = "src" Then Return "src"
	If Path.StartsWith("x") Then Return "mix"
	Dim last As String = LastPart(Path)
	If IsEqPath(Path) Then
		Select last
			Case "freq"
				Return "freq"
			Case "gain"
				Return "eqgain"
			Case "q"
				Return "q"
		End Select
		Return "bool"
	End If
	Select last
		Case "gain", "delay", "freq", "type", "thr", "atk", "rel"
			Return last
	End Select
	Return "bool"
End Sub

'Clamps and rounds a value to what the DSP accepts for that path (the old app's UI limits).
Public Sub Normalize(Path As String, V As Object) As Object
	Dim k As String = KindOf(Path)
	If k = "bool" Then Return V
	Dim d As Double = V
	Select k
		Case "gain"
			Return Round2(Max(-60, Min(6, d)), 1)
		Case "delay"
			Return Round2(Max(0, Min(20, d)), 2)
		Case "freq"
			Dim i As Int = Round(Max(20, Min(20000, d)))
			Return i
		Case "type"
			Dim i As Int = Round(Max(0, Min(13, d)))
			Return i
		Case "eqgain"
			Return Round2(Max(-15, Min(15, d)), 1)
		Case "q"
			Return Round2(Max(0.3, Min(15, d)), 2)
		Case "mix", "src"
			Dim i As Int = Round(Max(0, Min(100, d)))
			Return i
		Case "thr"
			Dim i As Int = Round(Max(-60, Min(6, d)))
			Return i
		Case "atk"
			Return Round2(Max(0, Min(200, d)), 1)
		Case "rel"
			Dim i As Int = Round(Max(0, Min(990, d)))
			Return i
		Case "ngthr"
			Dim i As Int = Round(Max(-120, Min(-60, d)))
			Return i
	End Select
	Return V
End Sub

Public Sub IsLinkedPath(Path As String) As Boolean
	If Path.StartsWith("e") And Path.StartsWith("ein.") = False Then Return True
	If Path.StartsWith("o") = False Then Return False
	Dim f As String = FieldOf(Path)
	Return f = "gain" Or f = "mute" Or f.StartsWith("hpf.") Or f.StartsWith("lpf.") Or f.StartsWith("lim.")
End Sub

'The partner channel's version of a linked path ("" if none).
Public Sub PartnerPath(S As DspState, Path As String) As String
	Dim ch As Int = ChannelOf(Path)
	If ch < 0 Or IsLinkedPath(Path) = False Then Return ""
	Dim partner As Int = Bit.Xor(ch, 1)
	If partner >= S.Outputs.Size Then Return ""
	Return Path.SubString2(0, 1) & partner & "." & FieldOf(Path)
End Sub

'Sets a value in the draft (normalized); with Linked also on the partner channel.
Public Sub SetValue(S As DspState, Path As String, V As Object, Linked As Boolean)
	V = Normalize(Path, V)
	SetRaw(S, Path, V)
	If Linked Then
		Dim pp As String = PartnerPath(S, Path)
		If pp <> "" Then SetRaw(S, pp, V)
	End If
End Sub

Private Sub SetRaw(S As DspState, Path As String, V As Object)
	Select Path
		Case "m.gain"
			S.Master.GainDb = V
			Return
		Case "m.mute"
			S.Master.Mute = V
			Return
		Case "ng.on"
			S.NgEnabled = V
			Return
		Case "ng.thr"
			S.NgThreshold = V
			Return
		Case "src"
			S.SrcAtten = V
			Return
	End Select
	If IsEqPath(Path) Then
		Dim b As EqBand = BandOf(S, Path)
		Select LastPart(Path)
			Case "freq"
				b.Freq = V
			Case "gain"
				b.GainDb = V
			Case "q"
				b.Q = V
			Case "on"
				b.Bypass = Not(V)
		End Select
		Return
	End If
	If Path.StartsWith("x") Then
		Dim ox As DspOutput = S.Outputs.Get(ChannelOf(Path))
		Dim iv As Int = V
		ox.Mix.Set(FieldOf(Path), iv)
		Return
	End If
	Dim o As DspOutput = S.Outputs.Get(ChannelOf(Path))
	Select FieldOf(Path)
		Case "gain"
			o.GainDb = V
		Case "mute"
			o.Mute = V
		Case "phase"
			o.Phase = V
		Case "delay"
			o.DelayMs = V
		Case "hpf.on"
			o.Hpf.Enabled = V
		Case "hpf.freq"
			o.Hpf.Freq = V
		Case "hpf.type"
			o.Hpf.FType = V
		Case "lpf.on"
			o.Lpf.Enabled = V
		Case "lpf.freq"
			o.Lpf.Freq = V
		Case "lpf.type"
			o.Lpf.FType = V
		Case "lim.thr"
			o.Limiter.ThresholdDb = V
		Case "lim.atk"
			o.Limiter.AttackMs = V
		Case "lim.rel"
			o.Limiter.ReleaseMs = V
	End Select
End Sub

'Replaces a whole EQ (Ch = -1: the input EQ) with copies of Bands; optionally the partner too.
Public Sub SetBands(S As DspState, Ch As Int, Bands As List, Linked As Boolean)
	SetBandsRaw(S, Ch, Bands)
	If Linked And Ch >= 0 Then
		Dim partner As Int = Bit.Xor(Ch, 1)
		If partner < S.Outputs.Size Then SetBandsRaw(S, partner, Bands)
	End If
End Sub

Private Sub SetBandsRaw(S As DspState, Ch As Int, Bands As List)
	Dim l As List
	l.Initialize
	For Each b As EqBand In Bands
		l.Add(Model.NewBand(b.Freq, b.GainDb, b.Q, b.BType, b.Bypass))
	Next
	If Ch < 0 Then
		S.InputEq = l
	Else
		Dim o As DspOutput = S.Outputs.Get(Ch)
		o.Eq = l
	End If
End Sub

Public Sub EqBandsOfChannel(S As DspState, Ch As Int) As List
	If Ch < 0 Then Return S.InputEq
	Dim o As DspOutput = S.Outputs.Get(Ch)
	Return o.Eq
End Sub

'Path prefix of a channel's EQ: "e3" or "ein".
Public Sub EqPrefix(Ch As Int) As String
	If Ch < 0 Then Return "ein"
	Return "e" & Ch
End Sub

'The parameter key (Model keys) a path belongs to, for dirty marking.
Public Sub KeyOf(Path As String) As String
	Select Path
		Case "m.gain", "m.mute"
			Return "master"
		Case "ng.on", "ng.thr"
			Return "ng"
		Case "src"
			Return "src_atten"
	End Select
	Dim ch As Int = ChannelOf(Path)
	If IsEqPath(Path) Then
		Dim parts() As String = Regex.Split("\.", Path)
		If Path.StartsWith("ein.") Then Return "eq/in/" & parts(1)
		Return "eq/" & ch & "/" & parts(1)
	End If
	If Path.StartsWith("x") Then Return "mix/" & ch
	Dim f As String = FieldOf(Path)
	If f = "gain" Or f = "mute" Or f = "phase" Then Return "gain/" & ch
	If f = "delay" Then Return "delay/" & ch
	If f.StartsWith("hpf.") Then Return "hpf/" & ch
	If f.StartsWith("lpf.") Then Return "lpf/" & ch
	If f.StartsWith("lim.") Then Return "limiter/" & ch
	Return ""
End Sub

'True when the draft value at Path differs from the device value.
Public Sub IsDirty(Device As DspState, Draft As DspState, Path As String) As Boolean
	Dim a As Object = GetValue(Device, Path)
	Dim b As Object = GetValue(Draft, Path)
	If a = Null Or b = Null Then Return False
	If a Is Boolean Then Return a.As(Boolean) <> b.As(Boolean)
	Return Abs(a.As(Double) - b.As(Double)) > 0.004
End Sub

'True when any band of the channel's EQ differs between the two states.
Public Sub EqDiffers(A As DspState, B As DspState, Ch As Int) As Boolean
	Dim la As List = EqBandsOfChannel(A, Ch)
	Dim lb As List = EqBandsOfChannel(B, Ch)
	If la.Size <> lb.Size Then Return True
	For i = 0 To la.Size - 1
		Dim x As EqBand = la.Get(i)
		Dim y As EqBand = lb.Get(i)
		If x.Freq <> y.Freq Or Abs(x.GainDb - y.GainDb) > 0.004 Or Abs(x.Q - y.Q) > 0.004 Or x.Bypass <> y.Bypass Then Return True
	Next
	Return False
End Sub

'One step up or down in 1/12 octave, always moving at least 1 Hz.
Public Sub StepFreq(F As Int, Dir As Int) As Int
	Dim n As Double = F * Power(2, Dir / 12)
	Dim r As Int
	If n >= 1000 Then
		r = Round(n / 10) * 10
	Else If n >= 200 Then
		r = Round(n / 5) * 5
	Else
		r = Round(n)
	End If
	If r = F Then r = F + Dir
	Return Max(20, Min(20000, r))
End Sub

'Q one step wider/narrower (x 1.08, like the PC's mouse wheel).
Public Sub StepQ(Q As Double, Dir As Int) As Double
	Dim n As Double = Q * Power(1.08, Dir)
	Return Round2(Max(0.3, Min(15, n)), 2)
End Sub

'Change list between the device and the draft, with the auto-apply guard for each item.
Public Sub Changes(Device As DspState, Draft As DspState) As List
	Dim out As List
	out.Initialize
	If Model.SameShape(Device, Draft) <> "" Then Return out
	For Each c As DspChange In Model.Diff(Device, Draft)
		Dim it As ChangeItem
		it.Initialize
		it.Key = c.Key
		it.Desc = c.Desc
		it.Guard = Model.GuardFor(c.Key, Device, Draft)
		out.Add(it)
	Next
	Return out
End Sub

'"CH3 gain -4 dB" -> "CH3 Mid L: gain -4 dB" using the friendly names.
Public Sub Friendly(Desc As String, Names As List) As String
	If Desc.StartsWith("CH") = False Then Return Desc
	Dim sp As Int = Desc.IndexOf(" ")
	If sp < 0 Then Return Desc
	Dim num As String = Desc.SubString2(2, sp)
	If IsNumber(num) = False Then Return Desc
	Dim ch As Int = num
	If Names.IsInitialized = False Or ch < 1 Or ch > Names.Size Then Return Desc
	Dim nm As String = Names.Get(ch - 1)
	If nm = "" Or nm = "CH" & ch Then Return "CH" & ch & ":" & Desc.SubString(sp)
	Return "CH" & ch & " " & nm & ":" & Desc.SubString(sp)
End Sub

'"CH3 Mid L", or just "CH3" when the name is empty or "CH3" itself.
Public Sub ChannelLabel(Ch As Int, Names As List) As String
	Dim base As String = "CH" & (Ch + 1)
	If Names.IsInitialized = False Or Ch >= Names.Size Then Return base
	Dim nm As String = Names.Get(Ch)
	nm = nm.Trim
	If nm = "" Or nm.ToUpperCase = base Then Return base
	Return base & "  " & nm
End Sub

Public Sub DefaultNames As List
	Dim l As List
	l.Initialize
	For i = 1 To Model.MAX_OUTPUTS 'generic: users wire their own systems
		l.Add("CH" & i)
	Next
	Return l
End Sub

Public Sub DefaultInputNames As List
	Dim l As List
	l.Initialize
	l.AddAll(Array As String("IN1", "IN2", "IN3", "IN4", "IN5", "IN6", "BT L", "BT R"))
	Return l
End Sub
