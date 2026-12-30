B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'Genres - genre presets: memory 1's tuning plus a gentle "tone" curve on the input EQ
'(a port of sixten/genres.py).
'
'The input EQ feeds every output, so a genre curve there changes the overall tone while the
'per-speaker tuning (crossovers, delays, per-channel EQ, gains) stays exactly as in the base
'memory. The DSP's EQ bands are peaking filters, so the curves use wide peaks (low Q) for
'shelf-like shapes. Each preset is trimmed by its largest boost (all channel gains go down by
'that much), so peak loudness stays the same as the base memory and only the tone changes.
'Pure logic; works for any model (it only touches the input EQ and the channel gains).

Sub Process_Globals
	Private Table As Map 'genre -> List of EqBand
	Private Names As List 'Rock, Rap, Pop, Acoustic
	Public Const BASE_MEMORY As Int = 1 'memory number as shown (slot 2)
	Public Const CURVE_POINTS As Int = 200
End Sub

Private Sub Init
	If Table.IsInitialized Then Return
	Table.Initialize
	Names.Initialize
	'(centre Hz, gain dB, Q) - deliberately gentle, wide filters
	Add("Rock", Array As Double(60, 4.0, 0.7, 400, -2.0, 0.9, 3000, 1.5, 1.0, 10000, 3.5, 0.7))
	Add("Rap", Array As Double(45, 5.0, 0.8, 100, 2.5, 0.9, 2500, -1.5, 1.2, 12000, 2.0, 0.8))
	Add("Pop", Array As Double(80, 2.5, 0.8, 300, -1.5, 1.0, 2500, 2.0, 1.0, 12000, 2.5, 0.8))
	Add("Acoustic", Array As Double(100, 1.5, 0.8, 250, -1.0, 1.0, 3000, 2.0, 0.9, 9000, 2.0, 0.8))
End Sub

Private Sub Add(Name As String, Triples() As Double)
	Dim l As List
	l.Initialize
	For i = 0 To Triples.Length - 1 Step 3
		l.Add(Model.NewBand(Triples(i), Triples(i + 1), Triples(i + 2), 0, False))
	Next
	Table.Put(Name, l)
	Names.Add(Name)
End Sub

'Rock, Rap, Pop, Acoustic.
Public Sub GenreNames As List
	Init
	Return Names
End Sub

Public Sub IsGenre(Name As String) As Boolean
	Init
	Return Table.ContainsKey(Name)
End Sub

'The genre's filters (List of EqBand, peaking, type 0).
Public Sub Filters(Name As String) As List
	Init
	Return Table.Get(Name)
End Sub

'Memory number (1-6, as shown) -> genre; memory 1 is the base. List of Array(Int, String).
Public Sub DefaultPlan As List
	Dim l As List
	l.Initialize
	l.Add(Array(2, "Rock"))
	l.Add(Array(3, "Rap"))
	l.Add(Array(4, "Pop"))
	l.Add(Array(5, "Acoustic"))
	Return l
End Sub

'The summed peaking curve at 200 log-spaced points 20 Hz .. 20 kHz (genres.curve_db).
Public Sub CurveDb(Bands As List) As Double()
	Dim out(CURVE_POINTS) As Double
	For i = 0 To CURVE_POINTS - 1
		Dim f As Double = 20 * Power(1000, i / (CURVE_POINTS - 1))
		Dim s As Double = 0
		For Each b As EqBand In Bands
			s = s + EqMath.PeakDb(f, b.Freq, b.GainDb, b.Q)
		Next
		out(i) = s
	Next
	Return out
End Sub

'How much to lower the channel gains so the curve's largest boost adds no loudness, rounded
'up to 0.5 dB (genres.trim_db).
Public Sub TrimDb(Bands As List) As Double
	Dim peak As Double = 0
	For Each v As Double In CurveDb(Bands)
		peak = Max(peak, v)
	Next
	Return Ceil(peak * 2) / 2
End Sub

'A copy of Base with the genre curve in free input-EQ bands (gain 0 and not bypassed; the
'existing bands are kept) and every channel gain lowered by the trim.
'Returns a Map: ok, error, state (DspState), trim (Double), bands (List of band indexes).
Public Sub ApplyGenre(Base As DspState, Genre As String) As Map
	Init
	If IsGenre(Genre) = False Then Return Fail("unknown genre " & Genre)
	Dim fl As List = Filters(Genre)
	Dim s As DspState = Model.CopyState(Base)
	Dim free As List
	free.Initialize
	For i = 0 To s.InputEq.Size - 1
		Dim b As EqBand = s.InputEq.Get(i)
		If b.GainDb = 0 And b.Bypass = False Then free.Add(i)
	Next
	If free.Size < fl.Size Then
		Return Fail($"memory ${BASE_MEMORY}'s input EQ has only ${free.Size} unused bands; ${Genre} needs ${fl.Size}"$)
	End If
	Dim used As List
	used.Initialize
	For i = 0 To fl.Size - 1
		Dim g As EqBand = fl.Get(i)
		Dim idx As Int = free.Get(i)
		s.InputEq.Set(idx, Model.NewBand(g.Freq, g.GainDb, g.Q, 0, False))
		used.Add(idx)
	Next
	Dim trim As Double = TrimDb(fl)
	For Each o As DspOutput In s.Outputs
		If o.GainDb - trim < -60 Then Return Fail($"lowering the gains by ${Model.FmtNum(trim)} dB would take a channel below -60 dB"$)
		o.GainDb = Round2(o.GainDb - trim, 2)
	Next
	Return CreateMap("ok": True, "error": "", "state": s, "trim": trim, "bands": used)
End Sub

Private Sub Fail(Msg As String) As Map
	Return CreateMap("ok": False, "error": Msg, "trim": 0)
End Sub

'Graph colour of a genre (the PC GUI's GENRE_COLORS: sub red, midbass orange, tweeter blue, mid green).
Public Sub Color(Genre As String) As Int
	Select Genre
		Case "Rock"
			Return 0xFFFF7A7A
		Case "Rap"
			Return 0xFFFFB74D
		Case "Pop"
			Return 0xFF4FC3F7
	End Select
	Return 0xFF81C784
End Sub

'"Rock: 60Hz +4dB, 400Hz -2dB, ...; channel gains -4 dB"
Public Sub Describe(Genre As String) As String
	Dim sb As StringBuilder
	sb.Initialize
	For Each b As EqBand In Filters(Genre)
		If sb.Length > 0 Then sb.Append(", ")
		sb.Append(b.Freq).Append("Hz ").Append(IIf(b.GainDb >= 0, "+", "")).Append(Model.FmtNum(b.GainDb)).Append("dB")
	Next
	Return Genre & ": " & sb.ToString & "; channel gains -" & Model.FmtNum(TrimDb(Filters(Genre))) & " dB"
End Sub
