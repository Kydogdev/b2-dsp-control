B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=13.1
@EndOfDesignText@
'BleTransport - the DSP's GATT link: BLE2 on Android, iBLE on iOS (port of sixten/ble.py).
'
'Only service AE30, write characteristic AE01 (write WITHOUT response) and notify
'characteristic AE02 (plus AE02's CCCD, via SetNotify) are ever touched. The second vendor
'service AE3A (possibly firmware update) is never read, written or subscribed to.
'
'API used by DspLink (the B4J test project has a simulated class with the same API):
'  SetLink(Link)                                  link gets Transport_Data / Transport_Disconnected
'  Connect(Id, TimeoutMs) As ResumableSub -> ""   or an error; notify is enabled and confirmed
'  WriteChunk(Data) As ResumableSub -> Boolean    one <= 20-byte write
'  Disconnect
'Events raised on the UI callback:
'  <EventName>_DeviceFound (Dev As Map)    keys: id, name, rssi, likely
'  <EventName>_BtState (PoweredOn As Boolean)

Sub Class_Globals
	#If B4A
	Private manager As BleManager2
	#Else If B4i
	Private manager As BleManager
	#End If
	Private mCallback As Object
	Private mEvent As String
	Private mLink As Object
	Public Description As String = ""
	Public PoweredOn As Boolean
	Public Scanning As Boolean
	Public Seen As Map 'id -> name, devices seen by any scan in this session
	Public WritesUnconfirmed As Int

	Private mConnected As Boolean
	Private mConnecting As Boolean
	Private connResult As Int '0 pending, 1 connected, -1 failed
	Private connServices As List
	Private notifyResult As Int
	Private writeResult As Int
	Private discovering As Boolean
	Private discoveredChars As List
	Private scanSession As Int
	Private scanStoppedAt As Long
	Private disconnectedAt As Long
	Private scanTarget As String
	Private targetFound As Boolean
	Private svcId As String
	Private writeId As String
	Private notifyId As String

	Public Const DSP_NAME As String = "Car Music"
	Public Const SERVICE_UUID As String = "0000ae30-0000-1000-8000-00805f9b34fb"
	Public Const WRITE_UUID As String = "0000ae01-0000-1000-8000-00805f9b34fb"
	Public Const NOTIFY_UUID As String = "0000ae02-0000-1000-8000-00805f9b34fb"
End Sub

Public Sub Initialize(Callback As Object, EventName As String)
	mCallback = Callback
	mEvent = EventName
	Seen.Initialize
	connServices.Initialize
	discoveredChars.Initialize
	manager.Initialize("manager")
End Sub

Public Sub SetLink(L As Object)
	mLink = L
End Sub

Public Sub getIsConnected As Boolean
	Return mConnected
End Sub

'"ae30" / "AE30" / "0000ae30-0000-1000-8000-00805f9b34fb" all match Short16 = "ae30".
'(AE3A never matches AE30, so it can't be picked up by accident.)
Private Sub IsUuid(Id As String, Short16 As String) As Boolean
	Dim s As String = Id.ToLowerCase
	Return s = Short16 Or s = "0000" & Short16 & "-0000-1000-8000-00805f9b34fb"
End Sub

' --- scanning --------------------------------------------------------------------------------

'Scans for TimeoutMs (UI scan: results arrive as DeviceFound events).
Public Sub StartScan(TimeoutMs As Int) As Boolean
	If PoweredOn = False Then Return False
	scanTarget = ""
	DoScan(TimeoutMs)
	Return True
End Sub

Private Sub DoScan(TimeoutMs As Int)
	If Scanning Then StopScan
	scanSession = scanSession + 1
	Dim mySession As Int = scanSession
	Scanning = True
	Try
		manager.Scan2(Null, False)
	Catch
		Scanning = False
		AppLog.Warn("scan failed: " & LastException.Message)
		Return
	End Try
	AppLog.Info("scanning")
	Sleep(TimeoutMs)
	If Scanning And mySession = scanSession Then StopScan
End Sub

Public Sub StopScan
	If Scanning Then
		Try
			manager.StopScan
		Catch
			AppLog.Warn("stop scan: " & LastException.Message)
		End Try
		scanStoppedAt = DateTime.Now
	End If
	Scanning = False
End Sub

'Scans until Id shows up (needed on iOS before connecting; helps on Android).
Private Sub ScanFor(Id As String, TimeoutMs As Int) As ResumableSub
	scanTarget = Id
	targetFound = False
	DoScan(TimeoutMs)
	Dim deadline As Long = DateTime.Now + TimeoutMs
	Do While targetFound = False And Scanning And DateTime.Now < deadline
		Sleep(50)
	Loop
	StopScan
	scanTarget = ""
	Return targetFound
End Sub

#If B4A
Private Sub manager_DeviceFound (Name As String, DeviceId As String, AdvertisingData As Map, RSSI As Double)
	Dim likely As Boolean = Name.StartsWith(DSP_NAME) Or AdvertisesAe30(AdvertisingData)
	FoundDevice(Name, DeviceId, RSSI, likely)
End Sub

'Advertising records 2/3 are 16-bit service UUID lists (little endian): AE30 = 30 AE.
Private Sub AdvertisesAe30(Adv As Map) As Boolean
	Try
		For Each key As Int In Array As Int(2, 3)
			Dim recs As List = manager.GetRecordsFromAdvertisingData(Adv, key)
			For r = 0 To recs.Size - 1
				Dim rec() As Byte = recs.Get(r)
				For i = 0 To rec.Length - 2 Step 2
					If Bit.And(rec(i), 0xFF) = 0x30 And Bit.And(rec(i + 1), 0xFF) = 0xAE Then Return True
				Next
			Next
		Next
	Catch
		Return False
	End Try
	Return False
End Sub
#Else If B4i
Private Sub manager_DeviceFound (Name As String, Id As String, AdvertisingData As Map, RSSI As Double)
	FoundDevice(Name, Id, RSSI, Name.StartsWith(DSP_NAME))
End Sub
#End If

Private Sub FoundDevice(Name As String, Id As String, Rssi As Double, Likely As Boolean)
	If Name = Null Then Name = ""
	Dim isNew As Boolean = Seen.ContainsKey(Id) = False
	If Name <> "" Or isNew Then Seen.Put(Id, Name)
	If scanTarget <> "" Then
		If Id = scanTarget Then targetFound = True
		Return
	End If
	If mCallback <> Null And SubExists(mCallback, mEvent & "_DeviceFound") Then
		CallSubDelayed2(mCallback, mEvent & "_DeviceFound", CreateMap("id": Id, "name": Name, "rssi": Rssi, "likely": Likely))
	End If
End Sub

Private Sub manager_StateChanged (State As Int)
	PoweredOn = State = manager.STATE_POWERED_ON
	AppLog.Info("Bluetooth state " & State & IIf(PoweredOn, " (on)", ""))
	If mCallback <> Null And SubExists(mCallback, mEvent & "_BtState") Then CallSubDelayed2(mCallback, mEvent & "_BtState", PoweredOn)
End Sub

' --- connecting ------------------------------------------------------------------------------

Public Sub Connect(Id As String, TimeoutMs As Int) As ResumableSub
	If PoweredOn = False Then Return "Bluetooth is off"
	Disconnect
	'find the device first (iOS can only connect to discovered peripherals)
	If Seen.ContainsKey(Id) = False Then
		Wait For (ScanFor(Id, 8000)) Complete (Found As Boolean)
		If Found = False Then
			#If B4i
			Return "DSP not found; is it powered and in range?"
			#Else
			AppLog.Info("DSP not seen in a scan; trying to connect directly")
			#End If
		End If
	End If
	StopScan
	'some stacks fail connecting right after a scan; and let a previous link finish closing
	Dim gap As Long = Max(scanStoppedAt + 300, disconnectedAt + 500) - DateTime.Now
	If gap > 0 Then Sleep(gap)
	connResult = 0
	mConnecting = True
	Try
		#If B4A
		manager.Connect2(Id, False)
		#Else If B4i
		manager.Connect(Id)
		#End If
	Catch
		mConnecting = False
		Return "connect failed: " & LastException.Message
	End Try
	Dim deadline As Long = DateTime.Now + TimeoutMs
	Do While connResult = 0 And DateTime.Now < deadline
		Sleep(20)
	Loop
	If connResult <> 1 Then
		Dim why As String = "connect timed out"
		If connResult = -1 Then why = "connection failed at link level"
		Abort
		Return why
	End If
	'the AE30 service (never AE3A)
	svcId = ""
	For Each s As String In connServices
		If IsUuid(s, "ae30") Then svcId = s
	Next
	If svcId = "" Then
		Abort
		Return "device has no AE30 service; is this the DSP?"
	End If
	#If B4A
	writeId = WRITE_UUID
	notifyId = NOTIFY_UUID
	Try
		Dim wp As Int = manager.GetCharacteristicProperties(svcId, writeId)
		Dim np As Int = manager.GetCharacteristicProperties(svcId, notifyId)
		AppLog.Info($"AE01 properties 0x${Proto.Hex2(wp)}, AE02 properties 0x${Proto.Hex2(np)}"$)
		If Bit.And(wp, 0x04) = 0 Then AppLog.Warn("AE01 has no write-without-response property")
	Catch
		Abort
		Return "AE30 service is missing AE01/AE02"
	End Try
	#Else If B4i
	'iOS discovers a service's characteristics when it is read; only AE30 is ever read.
	discovering = True
	discoveredChars.Clear
	manager.ReadData(svcId)
	Dim dl As Long = DateTime.Now + 5000
	Do While discovering And connResult = 1 And DateTime.Now < dl
		Sleep(20)
	Loop
	discovering = False
	writeId = ""
	notifyId = ""
	For Each c As String In discoveredChars
		If IsUuid(c, "ae01") Then writeId = c
		If IsUuid(c, "ae02") Then notifyId = c
	Next
	If writeId = "" Or notifyId = "" Then
		Abort
		Return "AE30 service is missing AE01/AE02"
	End If
	#End If
	If connResult <> 1 Then
		Abort
		Return "link dropped while setting up"
	End If
	'enable notifications and wait until they are on, before any write
	notifyResult = 0
	#If B4A
	Dim ok As Boolean = manager.SetNotify(svcId, notifyId, True)
	If ok = False Then
		Abort
		Return "enabling notifications failed"
	End If
	Dim nd As Long = DateTime.Now + 5000
	Do While notifyResult = 0 And connResult = 1 And DateTime.Now < nd
		Sleep(20)
	Loop
	If notifyResult = -1 Then
		Abort
		Return "enabling notifications failed (CCCD write)"
	End If
	If notifyResult = 0 And connResult = 1 Then AppLog.Warn("notify enable not confirmed by a DescriptorWrite event; the handshake will prove it")
	#Else If B4i
	manager.SetNotify(svcId, notifyId, True)
	Sleep(500) 'iBLE has no confirmation event; the handshake reply proves notifications work
	#End If
	If connResult <> 1 Then
		Abort
		Return "link dropped while enabling notifications"
	End If
	mConnecting = False
	mConnected = True
	Dim nm As String = Seen.GetDefault(Id, "")
	If nm = "" Then nm = "DSP"
	Description = nm & " " & Id
	AppLog.Info("connected to " & Description)
	Return ""
End Sub

Private Sub Abort
	mConnecting = False
	mConnected = False
	disconnectedAt = DateTime.Now
	Try
		manager.Disconnect
	Catch
		AppLog.Debug("disconnect: " & LastException.Message)
	End Try
End Sub

Public Sub Disconnect
	Dim was As Boolean = mConnected Or mConnecting
	mConnected = False
	mConnecting = False
	connResult = -1
	If was Then
		disconnectedAt = DateTime.Now
		Try
			manager.Disconnect
		Catch
			AppLog.Debug("disconnect: " & LastException.Message)
		End Try
	End If
End Sub

Private Sub manager_Connected (Services As List)
	If mConnecting = False Then Return
	connServices = Services
	connResult = 1
End Sub

Private Sub manager_Disconnected
	If mConnecting Then
		connResult = -1 'a failed connect also arrives here
		Return
	End If
	If mConnected Then
		mConnected = False
		AppLog.Warn("BLE disconnected")
		If mLink <> Null Then CallSub(mLink, "Transport_Disconnected")
	End If
End Sub

Private Sub manager_DataAvailable (ServiceId As String, Characteristics As Map)
	If IsUuid(ServiceId, "ae30") = False Then Return
	If discovering Then
		For Each k As String In Characteristics.Keys
			discoveredChars.Add(k)
		Next
		discovering = False
		Return
	End If
	If mConnected = False Then Return
	For Each k As String In Characteristics.Keys
		If IsUuid(k, "ae02") Then
			Dim b() As Byte = Characteristics.Get(k)
			If mLink <> Null And b.Length > 0 Then CallSub2(mLink, "Transport_Data", b)
		End If
	Next
End Sub

#If B4A
Private Sub manager_DescriptorWrite (Success As Boolean, Descriptor As Object)
	If Success Then notifyResult = 1 Else notifyResult = -1
End Sub

Private Sub manager_WriteComplete (Characteristic As String, Status As Int)
	If Status = 0 Then writeResult = 1 Else writeResult = -1
End Sub
#End If

' --- writing ---------------------------------------------------------------------------------

'One write-without-response of at most 20 bytes. False = this chunk failed (the link then
'resends the whole frame).
Public Sub WriteChunk(Data() As Byte) As ResumableSub
	If mConnected = False Then Return False
	#If B4A
	writeResult = 0
	Try
		manager.WriteData(svcId, writeId, Data)
	Catch
		AppLog.Warn("write failed: " & LastException.Message)
		Return False
	End Try
	'wait for the local stack to take the chunk (onCharacteristicWrite)
	Dim deadline As Long = DateTime.Now + 600
	Do While writeResult = 0 And mConnected And DateTime.Now < deadline
		Sleep(2)
	Loop
	If writeResult = -1 Then Return False
	If writeResult = 0 And mConnected Then
		WritesUnconfirmed = WritesUnconfirmed + 1
		If WritesUnconfirmed = 1 Then AppLog.Warn("no WriteComplete event for a chunk; relying on the reply to confirm it")
	End If
	#Else If B4i
	Try
		manager.WriteData(svcId, writeId, Data)
	Catch
		AppLog.Warn("write failed: " & LastException.Message)
		Return False
	End Try
	#End If
	Return mConnected
End Sub
