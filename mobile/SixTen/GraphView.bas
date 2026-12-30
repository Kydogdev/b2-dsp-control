B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=13.1
@EndOfDesignText@
'GraphView - a log-frequency response graph (20 Hz .. 20 kHz) drawn with B4XCanvas, like the
'PC GUI's makeGraph. Curves come from EqMath (240-point grid). In EQ mode the bands are drawn
'as dots that can be dragged (frequency and gain) or tapped to select.
'
'Event raised on the callback:
'  <EventName>_Drag (Index As Int, Info As Map)   Info: phase ("down"/"move"/"up"), freq, gain

Sub Class_Globals
	Type GraphCurve (Pts() As Double, Color As Int, Width As Float, Dashed As Boolean)
	Type GraphHandle (Freq As Double, Gain As Double, IsOn As Boolean, Selected As Boolean)

	Public Base As B4XView
	Private xui As XUI
	Private cvs As B4XCanvas
	Private mCallback As Object
	Private mEvent As String
	Private Curves As List
	Public Handles As List
	Public YMin As Double = -18
	Public YMax As Double = 18
	Public YStep As Double = 6
	Public HandleColor As Int = 0xFF4DA3FF
	Public Draggable As Boolean
	Private mL, mR, mT, mB As Int
	Private dragIdx As Int = -1
	Private Const C_GRID As Int = 0xFF2E3640
	Private Const C_AXIS As Int = 0xFF8B96A3
	Private Const C_PLOT As Int = 0xFF161B21
End Sub

Public Sub Initialize(Callback As Object, EventName As String)
	mCallback = Callback
	mEvent = EventName
	Curves.Initialize
	Handles.Initialize
	Base = xui.CreatePanel("pnl")
	mL = 34dip
	mR = 8dip
	mT = 8dip
	mB = 20dip
End Sub

'Adds the graph to Parent. The size must be known here (never taken from a B4A ScrollView
'inner panel, which reports -1 until it is laid out).
Public Sub AddTo(Parent As B4XView, X As Int, Y As Int, W As Int, H As Int)
	Parent.AddView(Base, X, Y, W, H)
	cvs.Initialize(Base)
End Sub

Public Sub Clear
	Curves.Clear
	Handles.Clear
End Sub

Public Sub AddCurve(Pts() As Double, Color As Int, Width As Float, Dashed As Boolean)
	Dim c As GraphCurve
	c.Initialize
	c.Pts = Pts
	c.Color = Color
	c.Width = Width
	c.Dashed = Dashed
	Curves.Add(c)
End Sub

Public Sub AddHandle(Freq As Double, Gain As Double, IsOn As Boolean, Selected As Boolean)
	Dim h As GraphHandle
	h.Initialize
	h.Freq = Freq
	h.Gain = Gain
	h.IsOn = IsOn
	h.Selected = Selected
	Handles.Add(h)
End Sub

Private Sub PlotW As Float
	Return Base.Width - mL - mR
End Sub

Private Sub PlotH As Float
	Return Base.Height - mT - mB
End Sub

Public Sub XOf(F As Double) As Float
	Return mL + (EqMath.Log10(F / 20) / 3) * PlotW
End Sub

Public Sub FreqOf(X As Float) As Double
	Return 20 * Power(1000, (X - mL) / PlotW)
End Sub

Public Sub YOf(Db As Double) As Float
	Dim d As Double = Max(YMin - 5, Min(YMax + 5, Db))
	Return mT + (YMax - d) / (YMax - YMin) * PlotH
End Sub

Public Sub DbOf(Y As Float) As Double
	Return YMax - (Y - mT) / PlotH * (YMax - YMin)
End Sub

Public Sub Draw
	If cvs.TargetRect.Width <= 0 Then Return
	EqMath.Init
	cvs.ClearRect(cvs.TargetRect)
	cvs.DrawRect(cvs.TargetRect, C_PLOT, True, 0)
	Dim fnt As B4XFont = xui.CreateDefaultFont(10)
	For Each f As Int In Array As Int(20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000)
		Dim x As Float = XOf(f)
		cvs.DrawLine(x, mT, x, mT + PlotH, C_GRID, 1dip)
		Dim lbl As String = f
		If f >= 1000 Then lbl = (f / 1000) & "k"
		cvs.DrawText(lbl, Min(Max(x, mL + 8dip), Base.Width - 10dip), Base.Height - 6dip, fnt, C_AXIS, "CENTER")
	Next
	Dim d As Double = YMin
	Do While d <= YMax + 0.001
		Dim y As Float = YOf(d)
		cvs.DrawLine(mL, y, mL + PlotW, y, IIf(d = 0, C_AXIS, C_GRID), IIf(d = 0, 1.5dip, 1dip))
		cvs.DrawText(Model.FmtNum(d), mL - 4dip, y + 4dip, fnt, C_AXIS, "RIGHT")
		d = d + YStep
	Loop
	Dim clip As B4XPath
	Dim pr As B4XRect
	pr.Initialize(mL, mT, mL + PlotW, mT + PlotH)
	clip.InitializeRoundedRect(pr, 0)
	cvs.ClipPath(clip)
	For Each c As GraphCurve In Curves
		DrawCurve(c)
	Next
	cvs.RemoveClip
	For Each h As GraphHandle In Handles
		Dim hx As Float = XOf(h.Freq)
		Dim hy As Float = YOf(h.Gain)
		Dim rad As Float = IIf(h.Selected, 9dip, 6dip)
		If h.IsOn Then
			cvs.DrawCircle(hx, hy, rad, IIf(h.Selected, HandleColor, C_PLOT), True, 0)
		End If
		cvs.DrawCircle(hx, hy, rad, HandleColor, False, 2dip)
	Next
	cvs.Invalidate
End Sub

Private Sub DrawCurve(C As GraphCurve)
	Dim n As Int = Min(C.Pts.Length, EqMath.N_POINTS)
	Dim px As Float = XOf(EqMath.Freqs(0))
	Dim py As Float = YOf(C.Pts(0))
	Dim run As Float = 0
	For i = 1 To n - 1
		Dim x As Float = XOf(EqMath.Freqs(i))
		Dim y As Float = YOf(C.Pts(i))
		Dim seg As Float = Sqrt((x - px) * (x - px) + (y - py) * (y - py))
		Dim drawIt As Boolean = True
		If C.Dashed Then drawIt = ((run + seg / 2) Mod 10dip) < 6dip 'about 6 on, 4 off
		If drawIt Then
			cvs.DrawLine(px, py, x, y, C.Color, C.Width)
			'round the joints of thick lines (B4XCanvas has no line caps); colours are opaque
			If C.Dashed = False And C.Width > 2.5dip Then cvs.DrawCircle(x, y, C.Width / 2, C.Color, True, 0)
		End If
		run = run + seg
		px = x
		py = y
	Next
End Sub

' --- touch ---------------------------------------------------------------------------------------

Private Sub pnl_Touch (Action As Int, X As Float, Y As Float)
	If Draggable = False Then Return
	Select Action
		Case Base.TOUCH_ACTION_DOWN
			dragIdx = Nearest(X, Y)
			If dragIdx < 0 Then Return
			#If B4A
			Dim jo As JavaObject = Base
			jo.RunMethod("requestDisallowInterceptTouchEvent", Array(True)) 'keep the scroll view from stealing the drag
			#End If
			Raise("down", X, Y)
		Case Base.TOUCH_ACTION_MOVE
			If dragIdx >= 0 Then Raise("move", X, Y)
		Case Base.TOUCH_ACTION_UP
			If dragIdx >= 0 Then Raise("up", X, Y)
			dragIdx = -1
	End Select
End Sub

'The handle nearest to (X, Y) within 28dip, or -1.
Private Sub Nearest(X As Float, Y As Float) As Int
	Dim best As Int = -1
	Dim bestD As Float = 28dip * 28dip
	For i = 0 To Handles.Size - 1
		Dim h As GraphHandle = Handles.Get(i)
		Dim dx As Float = XOf(h.Freq) - X
		Dim dy As Float = YOf(h.Gain) - Y
		Dim dd As Float = dx * dx + dy * dy
		If dd < bestD Or (dd = bestD And h.Selected) Then
			bestD = dd
			best = i
		End If
	Next
	Return best
End Sub

Private Sub Raise(Phase As String, X As Float, Y As Float)
	Dim f As Double = Min(20000, Max(20, FreqOf(Max(mL, Min(mL + PlotW, X)))))
	Dim g As Double = Min(15, Max(-15, DbOf(Y)))
	If mCallback <> Null And SubExists(mCallback, mEvent & "_Drag") Then
		CallSub3(mCallback, mEvent & "_Drag", dragIdx, CreateMap("phase": Phase, "freq": f, "gain": g))
	End If
End Sub
