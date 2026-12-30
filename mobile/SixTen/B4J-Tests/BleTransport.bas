B4J=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=10.3
@EndOfDesignText@
'BleTransport (SIMULATED, B4J tests only) - same public API as the real BLE transport in
'the shared folder, backed by SimDsp with fault injection (port of sixten/sim.py
'SimTransport): failed or hung connects, lost write chunks, lost or late replies, and links
'that drop mid-session. Replies arrive as 20-byte notifications, the last one zero padded,
'exactly like the real DSP.

Sub Class_Globals
	Public Dev As SimDsp
	Private mLink As Object
	Private mConnected As Boolean
	Private rx As FrameParser
	Private session As Int
	Public Description As String = "simulated SixTen"
	Public ConnectFail As Double
	Public ConnectHang As Double
	Public ChunkDrop As Double
	Public ReplyDrop As Double
	Public ReplyLate As Double
	Public LinkDrop As Double
	Public LatencyMs As Int = 2
	Public LateDelayMs As Int = 400
	Public Connects As Int
	Public ChunksWritten As Int
	Public FailNextWrites As Int 'report this many chunk writes as failed
	'the parts of the real transport's API the UI uses
	Public PoweredOn As Boolean = True
	Public Scanning As Boolean
	Private mCallback As Object
	Private mEvent As String
End Sub

'If the Java system property sixten.simstate names a sixten-settings/1 file, the simulated
'DSP starts with those settings (used by the B4J UI harness).
Public Sub Initialize(Callback As Object, EventName As String)
	mCallback = Callback
	mEvent = EventName
	Dev.Initialize
	rx.Initialize
	Try
		Dim sys As JavaObject
		sys.InitializeStatic("java.lang.System")
		Dim path As Object = sys.RunMethod("getProperty", Array("sixten.simstate"))
		If path <> Null And File.Exists("", path) Then
			Dim jp As JSONParser
			jp.Initialize(File.ReadString("", path))
			Dim s As DspState = Model.FromJson(jp.NextObject)
			If s.IsInitialized Then
				s.PresetNames = Dev.S.PresetNames
				s.PresetCurrent = 2
				s.PresetStartup = 2
				s.PresetValid = 0xFC
				Dim pf As DspProfile = Model.ProfileByOutputs(s.Outputs.Size)
				If pf.IsInitialized Then Dev.ProId = pf.ProId 'a 12-channel file makes it a Six Twelve
				Dev.S = s
				For i = 2 To 7
					Dev.Mem.Put(i, Model.CopyState(s))
				Next
				Dev.S.PresetNames.Put(3, "Road trip")
			End If
		End If
	Catch
		Log("sim-state.json: " & LastException.Message)
	End Try
End Sub

Public Sub StartScan(TimeoutMs As Int) As Boolean
	Scanning = True
	SimScan(TimeoutMs)
	Return True
End Sub

Private Sub SimScan(TimeoutMs As Int)
	Sleep(300)
	If mCallback <> Null And SubExists(mCallback, mEvent & "_DeviceFound") Then
		CallSub2(mCallback, mEvent & "_DeviceFound", CreateMap("id": "SIM", "name": "Car Music(BLE)", "rssi": -48, "likely": True))
		CallSub2(mCallback, mEvent & "_DeviceFound", CreateMap("id": "AA:BB:CC:00:11:22", "name": "JBL Flip", "rssi": -77, "likely": False))
	End If
	Sleep(TimeoutMs)
	Scanning = False
End Sub

Public Sub StopScan
	Scanning = False
End Sub

Public Sub SetLink(L As Object)
	mLink = L
End Sub

Public Sub getIsConnected As Boolean
	Return mConnected
End Sub

Public Sub Clean
	ConnectFail = 0
	ConnectHang = 0
	ChunkDrop = 0
	ReplyDrop = 0
	ReplyLate = 0
	LinkDrop = 0
End Sub

Public Sub Awful
	ConnectFail = 0.6
	ConnectHang = 0.1
	ChunkDrop = 0.03
	ReplyDrop = 0.05
	ReplyLate = 0.03
	LinkDrop = 0.04
End Sub

Private Sub Chance(P As Double) As Boolean
	Return Rnd(0, 100000) < P * 100000
End Sub

Public Sub Connect(Id As String, TimeoutMs As Int) As ResumableSub
	Sleep(LatencyMs)
	Dim r As Int = Rnd(0, 100000)
	If r < ConnectHang * 100000 Then
		Sleep(TimeoutMs) 'the real transport gives up after its hard timeout
		Return "connect timed out"
	End If
	If r < (ConnectHang + ConnectFail) * 100000 Then Return "simulated connect failure (HCI 0x3E)"
	rx.Reset
	session = session + 1
	mConnected = True
	Connects = Connects + 1
	Return ""
End Sub

Public Sub Disconnect
	mConnected = False
	session = session + 1
End Sub

Public Sub WriteChunk(Data() As Byte) As ResumableSub
	If mConnected = False Then Return False
	Sleep(0)
	If FailNextWrites > 0 Then
		FailNextWrites = FailNextWrites - 1
		Return False
	End If
	ChunksWritten = ChunksWritten + 1
	If Chance(ChunkDrop) Then Return True 'lost on air; write-without-response gives no error
	For Each f As DspFrame In rx.Feed(Data)
		Dim reply() As Byte = Dev.Handle(f)
		If Chance(LinkDrop) Then
			CallSubDelayed(Me, "DoDrop")
			Return True
		End If
		If reply.Length = 0 Or Chance(ReplyDrop) Then Continue
		Dim delay As Int = LatencyMs
		If Chance(ReplyLate) Then delay = delay + LateDelayMs
		DeliverLater(session, reply, delay)
	Next
	Return True
End Sub

Private Sub DeliverLater(Sess As Int, Data() As Byte, DelayMs As Int)
	Sleep(DelayMs)
	If mConnected = False Or Sess <> session Then Return
	Dim parts As List = Proto.Chunks(Data, 20)
	For i = 0 To parts.Size - 1
		Dim c() As Byte = parts.Get(i)
		If c.Length < 20 Then 'the real DSP zero-pads its last notification
			Dim padded(20) As Byte
			Proto.CopyBytes(c, 0, padded, 0, c.Length)
			c = padded
		End If
		If mConnected = False Or Sess <> session Then Return
		CallSub2(mLink, "Transport_Data", c)
	Next
End Sub

'Simulates the link going down (as BLE2's Disconnected event would).
Public Sub DoDrop
	If mConnected Then
		mConnected = False
		session = session + 1
		CallSub(mLink, "Transport_Disconnected")
	End If
End Sub
