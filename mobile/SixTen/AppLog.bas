B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'AppLog - in-memory ring buffer of log lines (shown on the More tab, shareable) plus Log().
'Debug lines (every TX/RX chunk) are kept only while Verbose is True.

Sub Process_Globals
	Private Lines As List
	Public Verbose As Boolean = False
	Public EchoToLog As Boolean = True
	Private Const MAX_LINES As Int = 600
End Sub

Private Sub Ensure
	If Lines.IsInitialized = False Then Lines.Initialize
End Sub

Public Sub Info(Text As String)
	Add("INFO", Text)
End Sub

Public Sub Warn(Text As String)
	Add("WARN", Text)
End Sub

Public Sub Error(Text As String)
	Add("ERROR", Text)
End Sub

Public Sub Debug(Text As String)
	If Verbose Then Add("DEBUG", Text)
End Sub

Public Sub Add(Level As String, Text As String)
	Ensure
	Dim line As String = Stamp(DateTime.Now) & " " & Level & " " & Text
	Lines.Add(line)
	If Lines.Size > MAX_LINES Then Lines.RemoveAt(0)
	If EchoToLog Then Log(line)
End Sub

Public Sub Stamp(T As Long) As String
	Return NumberFormat(DateTime.GetHour(T), 2, 0) & ":" & NumberFormat(DateTime.GetMinute(T), 2, 0) & ":" & _
		NumberFormat(DateTime.GetSecond(T), 2, 0) & "." & NumberFormat(T Mod 1000, 3, 0)
End Sub

Public Sub AllText As String
	Ensure
	Dim sb As StringBuilder
	sb.Initialize
	For Each l As String In Lines
		sb.Append(l).Append(Chr(10))
	Next
	Return sb.ToString
End Sub

Public Sub LastLines(Count As Int) As List
	Ensure
	Dim r As List
	r.Initialize
	For i = Max(0, Lines.Size - Count) To Lines.Size - 1
		r.Add(Lines.Get(i))
	Next
	Return r
End Sub

Public Sub Clear
	Ensure
	Lines.Clear
End Sub
