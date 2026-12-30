B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'EqMath - response curves for drawing (the same analog prototypes as the PC GUI's
'index.html: peakDb, filterMag incl. Bessel) and the REW filter-file parser (a port of
'sixten/autoeq.py parse_rew_filters). Pure logic, covered by SelfTest.

Sub Process_Globals
	Public Freqs() As Double 'the 240-point log grid 20 Hz .. 20 kHz used by every curve
	Private BesselC As Map 'order -> coefficient array
	Private BesselNorm As Map
	Public Const N_POINTS As Int = 240
End Sub

Public Sub Init
	If BesselC.IsInitialized Then Return
	Dim f(N_POINTS) As Double
	For i = 0 To N_POINTS - 1
		f(i) = 20 * Power(1000, i / (N_POINTS - 1))
	Next
	Freqs = f
	BesselC.Initialize
	BesselC.Put(2, Array As Double(1, 3, 3))
	BesselC.Put(4, Array As Double(1, 10, 45, 105, 105))
	BesselC.Put(6, Array As Double(1, 21, 210, 1260, 4725, 10395, 10395))
	BesselC.Put(8, Array As Double(1, 36, 630, 6930, 51975, 270270, 945945, 2027025, 2027025))
	BesselNorm.Initialize
	BesselNorm.Put(2, 1.36165)
	BesselNorm.Put(4, 2.11391)
	BesselNorm.Put(6, 2.70339)
	BesselNorm.Put(8, 3.17961)
End Sub

Public Sub Log10(V As Double) As Double
	Return Logarithm(V, 10)
End Sub

' --- peaking EQ ---------------------------------------------------------------------------------

Public Sub PeakDb(F As Double, Fc As Double, GainDb As Double, Q As Double) As Double
	If GainDb = 0 Or Fc <= 0 Or Q <= 0 Then Return 0
	Dim a As Double = Power(10, GainDb / 40)
	Dim x As Double = F / Fc
	Dim re As Double = 1 - x * x
	Return 20 * Log10(Hypot(re, x * a / Q) / Hypot(re, x / (a * Q)))
End Sub

Private Sub Hypot(A As Double, B As Double) As Double
	Return Sqrt(A * A + B * B)
End Sub

'Sum of the bands' responses on the Freqs grid. Bypassed bands contribute nothing.
Public Sub EqCurve(Bands As List) As Double()
	Init
	Dim out(N_POINTS) As Double
	For Each b As EqBand In Bands
		If b.Bypass Or b.GainDb = 0 Then Continue
		For i = 0 To N_POINTS - 1
			out(i) = out(i) + PeakDb(Freqs(i), b.Freq, b.GainDb, b.Q)
		Next
	Next
	Return out
End Sub

' --- crossover filters --------------------------------------------------------------------------

'Magnitude (linear) of filter type T (index into Model.FilterTypes) at F; High = high-pass.
Public Sub FilterMag(F As Double, Fc As Double, T As Int, High As Boolean) As Double
	Init
	Dim name As String = Model.FilterTypeName(T)
	If name.Length < 3 Then Return 1
	Dim fam As String = name.SubString2(0, 2)
	Dim slope As Int = name.SubString(2)
	Dim order As Int
	Select slope
		Case 6
			order = 1
		Case 12
			order = 2
		Case 18
			order = 3
		Case 24
			order = 4
		Case 36
			order = 6
		Case Else
			order = 8
	End Select
	Dim x As Double = F / Fc
	If High Then x = Fc / F
	If fam = "BW" Then Return 1 / Sqrt(1 + Power(x, 2 * order))
	If fam = "LR" Then Return 1 / (1 + Power(x, order))
	'Bessel: s = j*x*k (low-pass); high-pass via s -> 1/s, normalised so -3 dB lands at fc
	Dim c() As Double = BesselC.Get(order)
	Dim k As Double = BesselNorm.Get(order)
	Dim im As Double = k * (F / Fc)
	If High Then im = -k / (F / Fc)
	'complex polynomial at s = j*im (Horner)
	Dim r As Double = 0
	Dim ii As Double = 0
	For Each co As Double In c
		Dim nr As Double = -ii * im + co
		Dim ni As Double = r * im
		r = nr
		ii = ni
	Next
	Return c(c.Length - 1) / Hypot(r, ii)
End Sub

'HPF x LPF of one output in dB on the Freqs grid.
Public Sub XoCurve(O As DspOutput) As Double()
	Init
	Dim out(N_POINTS) As Double
	For i = 0 To N_POINTS - 1
		Dim m As Double = 1
		If O.Hpf.Enabled Then m = m * FilterMag(Freqs(i), O.Hpf.Freq, O.Hpf.FType, True)
		If O.Lpf.Enabled Then m = m * FilterMag(Freqs(i), O.Lpf.Freq, O.Lpf.FType, False)
		out(i) = 20 * Log10(Max(m, 0.000001))
	Next
	Return out
End Sub

' --- REW / Equalizer APO filter files -----------------------------------------------------------

'Parses REW "Export filter settings as text" (or Equalizer APO) text:
'  Filter  1: ON  PK       Fc   63.70 Hz  Gain  -6.40 dB  Q  4.360
'Returns a Map: ok (Boolean), error (String), bands (List of EqBand, sorted by frequency),
'warnings (List of String). Values are clamped to the DSP's limits with a warning.
Public Sub ParseRew(Text As String) As Map
	Dim bands As List
	bands.Initialize
	Dim warnings As List
	warnings.Initialize
	Dim found As Int = 0
	Dim pattern As String = "Filter\s*(\d+)\s*:\s*(ON|OFF)\s+(\w+)(?:\s+Fc\s+([\d.,]+)\s*(k?Hz))?(?:\s+Gain\s+([-+\d.,]+)\s*dB)?(?:\s+Q\s+([\d.,]+))?"
	For Each line As String In Regex.Split("\r?\n", Text)
		Dim m As Matcher = Regex.Matcher2(pattern, Regex.CASE_INSENSITIVE, line)
		If m.Find = False Then Continue
		found = found + 1
		Dim num As String = m.Group(1)
		Dim onOff As String = m.Group(2)
		Dim kind As String = m.Group(3).ToUpperCase
		If onOff.ToUpperCase = "OFF" Or kind = "NONE" Then Continue
		If kind <> "PK" And kind <> "PEQ" And kind <> "PEAK" And kind <> "MODAL" Then
			warnings.Add($"filter ${num}: type ${m.Group(3)} isn't supported (peaking only); skipped"$)
			Continue
		End If
		Dim fcS As String = GroupOrEmpty(m, 4)
		Dim gS As String = GroupOrEmpty(m, 6)
		Dim qS As String = GroupOrEmpty(m, 7)
		If fcS = "" Or gS = "" Or qS = "" Then
			warnings.Add($"filter ${num}: missing Fc/Gain/Q; skipped"$)
			Continue
		End If
		Dim f As Double = fcS.Replace(",", ".")
		If GroupOrEmpty(m, 5).ToLowerCase = "khz" Then f = f * 1000
		Dim g As Double = gS.Replace(",", ".")
		Dim q As Double = qS.Replace(",", ".")
		Dim cf As Double = Min(20000, Max(20, f))
		Dim cg As Double = Min(15, Max(-15, g))
		Dim cq As Double = Min(15, Max(0.3, q))
		If RoundEven(cf) <> RoundEven(f) Or Round2(cg, 1) <> Round2(g, 1) Or Round2(cq, 2) <> Round2(q, 2) Then
			warnings.Add($"filter ${num}: limited to the DSP's range (${Model.FmtNum(f)} Hz ${Model.FmtDb(g)} Q${Model.FmtNum(q)} -> ${Model.FmtNum(cf)} Hz ${Model.FmtDb(cg)} Q${Model.FmtNum(cq)})"$)
		End If
		Dim b As EqBand = Model.NewBand(RoundEven(cf), Round2(cg, 1), Round2(cq, 2), 0, False)
		If b.GainDb <> 0 Then bands.Add(b)
	Next
	If found = 0 Then Return CreateMap("ok": False, "error": "no filters found. In REW's EQ window use 'Export filter settings as text' (Generic equaliser).", "bands": bands, "warnings": warnings)
	If bands.Size > Model.N_BANDS Then Return CreateMap("ok": False, "error": bands.Size & " filters, but a channel has only " & Model.N_BANDS & " bands", "bands": bands, "warnings": warnings)
	bands.SortType("Freq", True)
	Return CreateMap("ok": True, "error": "", "bands": bands, "warnings": warnings)
End Sub

'Python's round(): halves go to the even neighbour (250.5 -> 250), as the PC tool does.
Public Sub RoundEven(V As Double) As Int
	Dim fl As Double = Floor(V)
	Dim d As Double = V - fl
	If d > 0.5 Then Return fl + 1
	If d < 0.5 Then Return fl
	If fl Mod 2 = 0 Then Return fl
	Return fl + 1
End Sub

Private Sub GroupOrEmpty(M As Matcher, I As Int) As String
	Dim s As String = M.Group(I)
	If s = Null Then Return ""
	Return s.Trim
End Sub

'The bands to put into a channel for imported filters: place each filter into its nearest
'default 1/3-octave slot and keep all 31 bands sorted by frequency (like the PC GUI's useBands).
Public Sub FillBands(Filters As List) As List
	Model.Init
	Dim out As List
	out.Initialize
	Dim used(Model.N_BANDS) As Boolean
	For i = 0 To Model.N_BANDS - 1
		out.Add(Model.NewBand(Model.EqFreqs.Get(i), 0, 4.32, 0, False))
	Next
	Dim flt As List
	flt.Initialize
	For Each b As EqBand In Filters
		If flt.Size >= Model.N_BANDS Then Exit
		flt.Add(b)
	Next
	flt.SortType("Freq", True)
	For Each b As EqBand In flt
		Dim lf As Double = Logarithm(Max(20, b.Freq), cE)
		Dim best As Int = -1
		Dim bestD As Double = 1e9
		For i = 0 To Model.N_BANDS - 1
			If used(i) Then Continue
			Dim df As Int = Model.EqFreqs.Get(i)
			Dim d As Double = Abs(Logarithm(df, cE) - lf)
			If d < bestD Then
				bestD = d
				best = i
			End If
		Next
		If best >= 0 Then
			used(best) = True
			out.Set(best, Model.NewBand(b.Freq, b.GainDb, b.Q, 0, False))
		End If
	Next
	out.SortType("Freq", True)
	Return out
End Sub

' --- colours (PC GUI dark theme) ------------------------------------------------------------------

'Colour of output Ch on a model with N outputs, following its factory site layout (cosmetic
'only; users wire their own): front pairs blue / green / orange, rear purple (a second rear
'pair pink), centre cyan, sub red.
Public Sub ChannelColor(N As Int, Ch As Int) As Int
	Dim front() As Int = Array As Int(0xFF4FC3F7, 0xFF81C784, 0xFFFFB74D)
	Dim site As Int = Model.SiteOf(N, Ch)
	Select site
		Case 0
			Return front(Min(2, Bit.ShiftRight(Ch, 1)))
		Case 1
			Dim firstRear As Int = Ch
			Do While firstRear > 0 And Model.SiteOf(N, firstRear - 1) = 1
				firstRear = firstRear - 1
			Loop
			If Ch - firstRear >= 2 Then Return 0xFFF06292
			Return 0xFFBA68C8
		Case 2
			Return 0xFF4DD0E1
		Case 3
			Return 0xFFFF7A7A
	End Select
	Dim c() As Int = Array As Int(0xFF4FC3F7, 0xFF81C784, 0xFFFFB74D, 0xFFBA68C8, 0xFFFF7A7A, 0xFF4DD0E1)
	Return c(Min(5, Bit.ShiftRight(Ch, 1)))
End Sub
