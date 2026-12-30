B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=13.1
@EndOfDesignText@
'DspDevice - high-level DSP operations on top of DspLink (port of sixten/device.py):
'read everything, the pending-edit queue (newest value per parameter wins), apply with
'read-back verify, and memories (read with the pst byte, save with verify, load).
'
'Event raised on the callback (direct CallSub, so progress shows while work continues):
'  <EventName>_Progress (P As Map)   with keys done, total (0 = unknown) and text

Sub Class_Globals
	Type OpResult (Ok As Boolean, Msg As String, Stopped As Boolean)

	Private mLink As DspLink
	Private mCallback As Object
	Private mEvent As String
	Public State As DspState 'what the device holds, as last read back
	Public HasState As Boolean
	Public Pending As List 'DspChange, oldest first; one entry per key
	Public StopRequested As Boolean
	Public NBands As Int = 31
	Public LastError As String
End Sub

Public Sub Initialize(Callback As Object, EventName As String, Link As DspLink)
	mCallback = Callback
	mEvent = EventName
	mLink = Link
	Pending.Initialize
	HasState = False
End Sub

Public Sub getLink As DspLink
	Return mLink
End Sub

Private Sub Progress(Done As Int, Total As Int, Text As String)
	If mCallback <> Null And SubExists(mCallback, mEvent & "_Progress") Then
		CallSub2(mCallback, mEvent & "_Progress", CreateMap("done": Done, "total": Total, "text": Text))
	End If
End Sub

Private Sub Res(Ok As Boolean, Msg As String) As OpResult
	Dim r As OpResult
	r.Initialize
	r.Ok = Ok
	r.Msg = Msg
	Return r
End Sub

'Only known models (SixTen 0xF135, Six Twelve 0xF137) are supported; anything else is refused
'before any write. The model always comes from the ProId the DSP reported.
Private Sub CheckProfile As String
	If mLink.HasInfo = False Then Return "not connected"
	If Model.IsKnownProId(mLink.Info.ProId) = False Then
		Return $"unknown device ProId 0x${Proto.Hex4(mLink.Info.ProId)} (supported: SixTen 0xF135, Six Twelve 0xF137); reading and writing are disabled"$
	End If
	Return ""
End Sub

'The connected model (uninitialized if not connected or unknown).
Public Sub getProfile As DspProfile
	Dim none As DspProfile
	If mLink.IsInitialized = False Or mLink.HasInfo = False Then Return none
	Return Model.ProfileFor(mLink.Info.ProId)
End Sub

'Number of outputs of the connected model (0 when unknown).
Public Sub getNOut As Int
	Dim p As DspProfile = getProfile
	If p.IsInitialized Then Return p.Outputs
	Return 0
End Sub

'Applies a whole target state (the draft): refuses one that doesn't fit this DSP (for example a
'10-channel file on a 12-channel Six Twelve), then sends the differences and verifies them.
Public Sub ApplyTarget(Target As DspState) As ResumableSub
	Dim e As String = CheckProfile
	If e <> "" Then Return Res(False, e)
	If HasState = False Then Return Res(False, "settings not read yet")
	Dim why As String = Model.SameShape(State, Target)
	If why <> "" Then Return Res(False, "Not sent: these settings don't fit this " & Model.ModelName(State.Outputs.Size) & " (" & why & ")")
	Pending.Clear
	Queue(Model.Diff(State, Target))
	Wait For (Flush(True, 3)) Complete (R As OpResult)
	Return R
End Sub

' --- reading ---------------------------------------------------------------------------------

Public Sub AllGroups As List
	Dim g As List
	g.Initialize
	g.AddAll(Array As String("presets", "gain", "delay", "hpf", "lpf", "limiter", "mix"))
	For ch = 0 To getNOut - 1
		g.Add("eq/" & ch)
	Next
	g.AddAll(Array As String("eq/in", "master", "ng", "src_atten", "voltage"))
	Return g
End Sub

'Groups each memory stores its own copy of (CCommon.GetDevPresetData). The mixer, master
'volume, noise gate and source attenuation are global, shared by all memories.
Public Sub MemoryGroups As List
	Dim g As List
	g.Initialize
	g.Add("delay")
	For ch = 0 To getNOut - 1
		g.Add("eq/" & ch)
	Next
	g.AddAll(Array As String("eq/in", "gain", "hpf", "lpf", "limiter"))
	Return g
End Sub

Public Sub GroupLabel(G As String) As String
	If G = "eq/in" Then Return "input EQ"
	If G.StartsWith("eq/") Then Return "EQ CH" & (G.SubString(3).As(Int) + 1)
	Return G
End Sub

'Reads everything into a fresh state; State is replaced only when the whole read worked.
Public Sub ReadAll As ResumableSub
	Dim e As String = CheckProfile
	If e <> "" Then Return Res(False, e)
	Dim s As DspState = Model.NewState(getNOut)
	s.Info = mLink.Info
	s.HasInfo = True
	Dim groups As List = AllGroups
	For i = 0 To groups.Size - 1
		Dim g As String = groups.Get(i)
		Progress(i + 1, groups.Size, "Reading " & GroupLabel(g))
		Wait For (ReadGroup(g, Model.PST_LIVE, s)) Complete (Err As String)
		If Err <> "" Then Return Res(False, "Reading " & GroupLabel(g) & ": " & Err)
	Next
	State = s
	HasState = True
	Return Res(True, "")
End Sub

Private Sub DoGet(Cmd As Int, Payload() As Byte) As ResumableSub
	Wait For (mLink.Request(Cmd, Payload)) Complete (R As LinkResult)
	If R.Ok = False Then LastError = R.Error
	Return R
End Sub

'Reads one group into Into. Pst selects the live settings (0) or a stored memory (2..7)
'for the per-memory groups. Returns "" or an error.
Public Sub ReadGroup(G As String, Pst As Int, Into As DspState) As ResumableSub
	Dim empty(0) As Byte
	Dim cmd As Int
	Dim payload() As Byte = empty
	Dim eqCh As Int = -1
	Select G
		Case "presets"
			Wait For (DoGet(Proto.CMD_PRESET_INFO_GET, empty)) Complete (R1 As LinkResult)
			If R1.Ok = False Then Return R1.Error
			Dim e As String = Model.ApplyReply(Into, Proto.CMD_PRESET_INFO_GET, R1.Frame.Payload, getNOut, -1)
			If e <> "" Then Return e
			cmd = Proto.CMD_PRESET_NAME_MULTI_GET
		Case "gain"
			cmd = Proto.CMD_GAIN_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, getNOut))
		Case "delay"
			cmd = Proto.CMD_DELAY_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, getNOut))
		Case "hpf"
			cmd = Proto.CMD_HPF_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, getNOut))
		Case "lpf"
			cmd = Proto.CMD_LPF_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, getNOut))
		Case "limiter"
			cmd = Proto.CMD_LIMIT_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, getNOut))
		Case "mix"
			cmd = Proto.CMD_MIXER_MULTI_GET
		Case "eq/in"
			cmd = Proto.CMD_EQ_IN_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, 0, NBands, 0))
		Case "master"
			cmd = Proto.CMD_MASTERVOL_GET
		Case "ng"
			cmd = Proto.CMD_NG_GET
		Case "src_atten"
			cmd = Proto.CMD_SRC_ATTEN_GET
		Case "voltage"
			cmd = Proto.CMD_VOLTAGE_GET
		Case Else
			If G.StartsWith("eq/") = False Then Return "unknown group " & G
			eqCh = G.SubString(3)
			cmd = Proto.CMD_EQ_MULTI_GET
			payload = Proto.BytesOf(Array(Pst, eqCh, NBands, 0))
	End Select
	Wait For (DoGet(cmd, payload)) Complete (R2 As LinkResult)
	If R2.Ok = False Then Return R2.Error
	Return Model.ApplyReply(Into, cmd, R2.Frame.Payload, getNOut, eqCh)
End Sub

' --- writing ---------------------------------------------------------------------------------

'Queues changes; a newer change of the same parameter replaces an older unsent one and moves
'to the end of the queue.
Public Sub Queue(Changes As List)
	For Each c As DspChange In Changes
		For i = Pending.Size - 1 To 0 Step -1
			Dim p As DspChange = Pending.Get(i)
			If p.Key = c.Key Then Pending.RemoveAt(i)
		Next
		Pending.Add(c)
	Next
End Sub

Public Sub PendingDescriptions As List
	Dim l As List
	l.Initialize
	For Each c As DspChange In Pending
		l.Add(c.Desc)
	Next
	Return l
End Sub

'Sends queued edits, then reads the affected settings back and resends any that didn't
'take. An edit leaves Pending only once it is acknowledged; with Verify it is re-queued if
'the read-back disagrees. Nothing is ever dropped silently: on failure the unsent edits
'stay in Pending and the result says why.
Public Sub Flush(Verify As Boolean, Rounds As Int) As ResumableSub
	Dim e As String = CheckProfile
	If e <> "" Then Return Res(False, e)
	If HasState = False Then Return Res(False, "settings not read yet")
	For rnum = 1 To Rounds
		If Pending.Size = 0 Then Return Res(True, "")
		Dim sent As Map
		sent.Initialize
		Dim total As Int = Pending.Size
		Dim done As Int = 0
		Do While Pending.Size > 0
			If StopRequested Then
				Dim r As OpResult = Res(False, "stopped")
				r.Stopped = True
				Return r
			End If
			Dim c As DspChange = Pending.Get(0)
			Progress(done + 1, total, c.Desc)
			Wait For (mLink.Request(c.Cmd, c.Payload)) Complete (LR As LinkResult)
			If LR.Ok = False Then Return Res(False, LR.Error)
			Dim idx As Int = Pending.IndexOf(c)
			If idx >= 0 Then Pending.RemoveAt(idx) 'unless a newer edit replaced it meanwhile
			sent.Put(c.Key, c)
			done = done + 1
			AppLog.Info("acknowledged: " & c.Desc)
		Loop
		If Verify = False Then Return Res(True, "")
		Dim groups As List
		groups.Initialize
		For Each k As String In sent.Keys
			Dim g As String = Model.GroupOf(k)
			If groups.IndexOf(g) < 0 Then groups.Add(g)
		Next
		For Each g As String In groups
			Progress(0, 0, "Verifying " & GroupLabel(g))
			Wait For (ReadGroup(g, Model.PST_LIVE, State)) Complete (Err As String)
			If Err <> "" Then Return Res(False, "verify read-back of " & GroupLabel(g) & " failed: " & Err)
		Next
		Dim bad As List
		bad.Initialize
		For Each k As String In sent.Keys
			If PendingHasKey(k) Then Continue
			Dim c As DspChange = sent.Get(k)
			If Proto.BytesEqual(Model.ChangeFor(k, State).Payload, c.Payload) = False Then bad.Add(c)
		Next
		If bad.Size = 0 Then
			AppLog.Info($"verified ${sent.Size} change(s) by read-back"$)
			If Pending.Size = 0 Then Return Res(True, "")
			Continue
		End If
		Dim descs As List
		descs.Initialize
		For Each c As DspChange In bad
			descs.Add(c.Desc)
			If PendingHasKey(c.Key) = False Then Pending.Add(c)
		Next
		AppLog.Warn($"round ${rnum}: ${bad.Size} change(s) not applied on the device, resending: ${Model.JoinList(descs, "; ")}"$)
		If rnum = Rounds Then Return Res(False, "the DSP did not take these changes: " & Model.JoinList(descs, "; "))
	Next
	If Pending.Size > 0 Then Return Res(False, "not all changes could be verified")
	Return Res(True, "")
End Sub

Private Sub PendingHasKey(K As String) As Boolean
	For Each c As DspChange In Pending
		If c.Key = K Then Return True
	Next
	Return False
End Sub

' --- genre presets (port of device.py create_genre_presets) ----------------------------------

'Builds genre presets from memory 1 (see Genres) and saves each to its memory, named after the
'genre. Plan = List of Array(memory number 1-6, genre). Every preset is checked before anything
'is written, each save is verified by read-back, and the live settings are always put back as
'they were at the end. Ok = all created and verified; otherwise Msg says what failed or didn't
'verify. Back up the target memories before calling this.
Public Sub CreateGenrePresets(Plan As List) As ResumableSub
	Dim e As String = CheckProfile
	If e <> "" Then Return Res(False, e)
	If Pending.Size > 0 Then Return Res(False, "there are unsent changes; apply them first")
	For pIdx = 0 To Plan.Size - 1
		Dim item() As Object = Plan.Get(pIdx)
		Dim mem As Int = item(0)
		Dim genre As String = item(1)
		If Genres.IsGenre(genre) = False Then Return Res(False, "unknown genre " & genre)
		If mem = Genres.BASE_MEMORY Then Return Res(False, "memory " & Genres.BASE_MEMORY & " is the base; it can't hold a genre preset")
		Dim se As String = CheckSlot(mem + 1)
		If se <> "" Then Return Res(False, se)
	Next
	Progress(0, 0, "Reading the current settings and memory " & Genres.BASE_MEMORY)
	Wait For (ReadAll) Complete (R As OpResult)
	If R.Ok = False Then Return R
	Dim original As DspState = Model.CopyState(State)
	Dim baseSlot As Int = Genres.BASE_MEMORY + 1
	Wait For (ReadMemory(baseSlot)) Complete (Base As DspState)
	If LastError <> "" Then Return Res(False, LastError)
	'all-or-nothing check before anything is written
	Dim built As List
	built.Initialize
	For pIdx = 0 To Plan.Size - 1
		Dim item() As Object = Plan.Get(pIdx)
		Dim g As Map = Genres.ApplyGenre(Base, item(1))
		If g.Get("ok") = False Then Return Res(False, g.Get("error"))
		built.Add(Array(item(0), item(1), g.Get("state")))
	Next
	Dim problems As List
	problems.Initialize
	Dim failure As String = ""
	For bi = 0 To built.Size - 1
		Dim b() As Object = built.Get(bi)
		Dim mem As Int = b(0)
		Dim genre As String = b(1)
		Progress(0, 0, "Building " & genre & " for memory " & mem)
		Wait For (ApplyTarget(b(2))) Complete (R1 As OpResult)
		If R1.Ok = False Then
			failure = genre & ": " & R1.Msg
			Exit
		End If
		Progress(0, 0, "Saving memory " & mem & " as " & genre)
		Wait For (PresetSave(mem + 1, genre)) Complete (R2 As OpResult)
		If R2.Ok = False Then
			If R2.Msg.Contains("doesn't read back") Then
				problems.Add("memory " & mem & " (" & genre & "): " & R2.Msg)
			Else
				failure = genre & ": " & R2.Msg
				Exit
			End If
		End If
	Next
	'finally: always put the live settings back
	Progress(0, 0, "Putting your live settings back")
	Dim restore As String = ""
	If Model.Diff(original, Base).Size = 0 Then
		'live was memory 1 unchanged: just reload it
		Wait For (PresetLoad(baseSlot)) Complete (R3 As OpResult)
		If R3.Ok Then
			Wait For (ReadAll) Complete (R4 As OpResult)
			If R4.Ok = False Then restore = R4.Msg
		Else
			restore = R3.Msg
		End If
	Else
		Wait For (ApplyTarget(original)) Complete (R5 As OpResult)
		If R5.Ok = False Then restore = R5.Msg
	End If
	Dim msgs As List
	msgs.Initialize
	If failure <> "" Then msgs.Add("not finished: " & failure)
	If problems.Size > 0 Then msgs.Add("didn't verify: " & Model.JoinList(problems, "; "))
	If restore <> "" Then msgs.Add("your live settings could not be put back: " & restore)
	If msgs.Size > 0 Then Return Res(False, Model.JoinList(msgs, ". "))
	Return Res(True, "")
End Sub

' --- password ---------------------------------------------------------------------------------
'The DSP doesn't enforce its password; we only let the user see, change or reset it so the
'vendor app keeps working (port of device.py password_get / password_set).

'Ok = read; Msg = the password.
Public Sub PasswordGet As ResumableSub
	Dim e As String = CheckProfile
	If e <> "" Then Return Res(False, e)
	Dim empty(0) As Byte
	Wait For (mLink.Request(Proto.CMD_PASSWORD_GET, empty)) Complete (LR As LinkResult)
	If LR.Ok = False Then Return Res(False, LR.Error)
	Return Res(True, Model.DecodePassword(LR.Frame.Payload))
End Sub

'Sets the password and verifies it by reading it back.
Public Sub PasswordSet(NewPw As String) As ResumableSub
	Dim e As String = Model.CheckPassword(NewPw)
	If e = "" Then e = CheckProfile
	If e <> "" Then Return Res(False, e)
	Wait For (mLink.Request(Proto.CMD_PASSWORD_SET, Model.PasswordPayload(NewPw))) Complete (LR As LinkResult)
	If LR.Ok = False Then Return Res(False, LR.Error)
	Wait For (PasswordGet) Complete (R As OpResult)
	If R.Ok = False Then Return Res(False, "set, but reading it back failed: " & R.Msg)
	If R.Msg <> NewPw Then Return Res(False, "the DSP reports the password as '" & R.Msg & "' after setting it")
	Return Res(True, NewPw)
End Sub

' --- memories --------------------------------------------------------------------------------

Private Sub CheckSlot(Slot As Int) As String
	Model.Init
	If Model.PresetSlots.IndexOf(Slot) < 0 Then Return "memory slot must be 2..7 (memory 1..6)"
	Return ""
End Sub

'A memory's stored settings, without loading it. Global settings come from the live state,
'since memories don't hold their own copy of those. Check LastError = "" afterwards.
Public Sub ReadMemory(Slot As Int) As ResumableSub
	LastError = CheckSlot(Slot)
	Dim mem As DspState
	If LastError <> "" Then Return mem
	If HasState = False Then
		LastError = "settings not read yet"
		Return mem
	End If
	mem = Model.CopyState(State)
	For Each g As String In MemoryGroups
		Progress(0, 0, $"Reading memory ${Slot - 1}: ${GroupLabel(g)}"$)
		Wait For (ReadGroup(g, Slot, mem)) Complete (Err As String)
		If Err <> "" Then
			LastError = $"reading memory ${Slot - 1} (${GroupLabel(g)}): ${Err}"$
			Return mem
		End If
	Next
	LastError = ""
	Return mem
End Sub

'Loads a memory into the live settings. The caller must re-read everything afterwards.
Public Sub PresetLoad(Slot As Int) As ResumableSub
	Dim e As String = CheckSlot(Slot)
	If e = "" Then e = CheckProfile
	If e <> "" Then Return Res(False, e)
	Wait For (mLink.Request(Proto.CMD_PRESET_LOAD, Proto.BytesOf(Array(Slot)))) Complete (LR As LinkResult)
	If LR.Ok = False Then Return Res(False, LR.Error)
	HasState = False 'everything live just changed
	Return Res(True, "")
End Sub

'Memory names: printable ASCII, at most 20 characters; empty -> the memory number.
Public Sub CleanPresetName(Name As String, Slot As Int) As String
	Dim sb As StringBuilder
	sb.Initialize
	For i = 0 To Name.Length - 1
		Dim c As Int = Asc(Name.CharAt(i))
		If c >= 32 And c < 127 Then sb.Append(Name.CharAt(i))
	Next
	Dim s As String = sb.ToString.Trim
	If s.Length > 20 Then s = s.SubString2(0, 20).Trim
	If s = "" Then s = "" & (Slot - 1)
	Return s
End Sub

'Stores the live settings in memory Slot under Name, then reads the memory back. The caller
'backs up the old contents first (ReadMemory). Ok = saved and verified; when the save was
'acknowledged but the read-back differs, Ok is False and Msg lists the differences.
Public Sub PresetSave(Slot As Int, Name As String) As ResumableSub
	Dim e As String = CheckSlot(Slot)
	If e = "" Then e = CheckProfile
	If e <> "" Then Return Res(False, e)
	If Pending.Size > 0 Then Return Res(False, "there are unsent changes; apply them before saving to a memory")
	If HasState = False Then Return Res(False, "settings not read yet")
	Dim clean As String = CleanPresetName(Name, Slot)
	Dim raw(20) As Byte
	Dim nb() As Byte = clean.GetBytes("ASCII")
	For i = 0 To 19
		If i < nb.Length Then raw(i) = nb(i) Else raw(i) = 32
	Next
	Dim payload() As Byte = Proto.Concat(Proto.BytesOf(Array(Slot)), raw)
	Progress(0, 0, $"Saving memory ${Slot - 1}"$)
	Wait For (mLink.Request(Proto.CMD_PRESET_SAVE, payload)) Complete (LR As LinkResult)
	If LR.Ok = False And LR.Rejected Then
		'The old app sent the name as Java's encoder buffer, which can carry 2 extra zero bytes.
		AppLog.Info("PRESET_SAVE with a 20-byte name was refused; retrying the old app's 22-byte form")
		Dim zz(2) As Byte
		Wait For (mLink.Request(Proto.CMD_PRESET_SAVE, Proto.Concat(payload, zz))) Complete (LR2 As LinkResult)
		LR = LR2
	End If
	If LR.Ok = False Then Return Res(False, LR.Error)
	Wait For (ReadGroup("presets", Model.PST_LIVE, State)) Complete (Err As String)
	If Err <> "" Then Return Res(False, "saved, but the read-back failed: " & Err)
	Wait For (ReadMemory(Slot)) Complete (Mem As DspState)
	If LastError <> "" Then Return Res(False, "saved, but the read-back failed: " & LastError)
	Dim problems As List
	problems.Initialize
	For Each c As DspChange In Model.Diff(State, Mem)
		problems.Add(c.Desc)
	Next
	Dim got As String = ""
	If State.PresetNames.ContainsKey(Slot) Then got = State.PresetNames.Get(Slot)
	If got <> clean Then problems.Add($"memory name reads back as '${got}', expected '${clean}'"$)
	If problems.Size > 0 Then Return Res(False, $"Memory ${Slot - 1} doesn't read back as expected: ${Model.JoinList(problems, "; ")}"$)
	Return Res(True, clean)
End Sub
