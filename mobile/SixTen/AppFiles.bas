B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'AppFiles - app settings and settings files (sixten-settings/1 JSON, same as the PC tool).
'Everything lives in the app's private folder (xui.DefaultFolder):
'  settings.json           app settings (remembered DSP, names, distances, options)
'  backups/*.json          automatic backup on every connect, memory backups
'  exports/*.json          files exported or imported by the user

Sub Process_Globals
	Private xui As XUI
	Public Settings As Map
	Public Const BACKUPS As String = "backups"
	Public Const EXPORTS As String = "exports"
	Private Const MAX_AUTO_BACKUPS As Int = 40
End Sub

Public Sub BaseDir As String
	Return xui.DefaultFolder
End Sub

Public Sub Dir(Folder As String) As String
	Return File.Combine(BaseDir, Folder)
End Sub

Public Sub Init
	File.MakeDir(BaseDir, BACKUPS)
	File.MakeDir(BaseDir, EXPORTS)
	LoadSettings
End Sub

' --- settings --------------------------------------------------------------------------------

Public Sub LoadSettings
	Settings.Initialize
	If File.Exists(BaseDir, "settings.json") Then
		Try
			Dim jp As JSONParser
			jp.Initialize(File.ReadString(BaseDir, "settings.json"))
			Settings = jp.NextObject
		Catch
			AppLog.Warn("settings.json unreadable, using defaults: " & LastException.Message)
			Settings.Initialize
		End Try
	End If
	Def("device_id", "")
	Def("device_name", "")
	Def("auto_connect", True)
	Def("auto_apply", False)
	Def("auto_delay_ms", 2500)
	Def("linked", True)
	Def("dist_unit", "cm")
	Def("verbose_log", False)
	If Settings.ContainsKey("names") = False Then Settings.Put("names", Edits.DefaultNames)
	If Settings.ContainsKey("input_names") = False Then Settings.Put("input_names", Edits.DefaultInputNames)
	Dim inames As List = Settings.Get("input_names")
	Do While inames.Size < Model.N_INPUTS
		inames.Add("IN" & (inames.Size + 1))
	Loop
	Dim names As List = Settings.Get("names")
	Do While names.Size < Model.MAX_OUTPUTS
		names.Add("CH" & (names.Size + 1))
	Loop
	If Settings.ContainsKey("distances") = False Then
		Dim d As List
		d.Initialize
		Settings.Put("distances", d)
	End If
	Dim dl As List = Settings.Get("distances")
	Do While dl.Size < Model.MAX_OUTPUTS
		dl.Add(-1) 'blank: nothing personal by default
	Loop
End Sub

Private Sub Def(Key As String, Value As Object)
	If Settings.ContainsKey(Key) = False Then Settings.Put(Key, Value)
End Sub

Public Sub SaveSettings
	Try
		Dim gen As JSONGenerator
		gen.Initialize(Settings)
		File.WriteString(BaseDir, "settings.json", gen.ToPrettyString(2))
	Catch
		AppLog.Error("could not save settings: " & LastException.Message)
	End Try
End Sub

Public Sub GetBool(Key As String) As Boolean
	Dim o As Object = Settings.Get(Key)
	If o Is Boolean Then Return o
	Return False
End Sub

Public Sub ChannelNames As List
	Return Settings.Get("names")
End Sub

Public Sub InputNames As List
	Return Settings.Get("input_names")
End Sub

'Adopts channel_names / input_names from a settings file, like the PC GUI does when it opens
'a file. Returns True if anything changed.
Public Sub AdoptNames(Text As String) As Boolean
	Dim changed As Boolean = False
	Try
		Dim jp As JSONParser
		jp.Initialize(Text)
		Dim m As Map = jp.NextObject
		Dim keys() As String = Array As String("channel_names", "input_names")
		Dim settingKeys() As String = Array As String("names", "input_names")
		For i = 0 To 1
			If m.ContainsKey(keys(i)) And m.Get(keys(i)) Is List Then
				Dim l As List = m.Get(keys(i))
				Dim ok As Boolean
				If i = 0 Then ok = Model.ProfileByOutputs(l.Size).IsInitialized Else ok = l.Size = Model.N_INPUTS
				If ok Then
					Dim target As List = Settings.Get(settingKeys(i))
					For j = 0 To l.Size - 1 'a 10-channel file leaves names 11 and 12 alone
						target.Set(j, "" & l.Get(j))
					Next
					changed = True
				End If
			End If
		Next
		If changed Then SaveSettings
	Catch
		AppLog.Warn("names in file not readable: " & LastException.Message)
	End Try
	Return changed
End Sub

' --- settings files --------------------------------------------------------------------------

Public Sub Stamp As String
	Dim t As Long = DateTime.Now
	Return NumberFormat2(DateTime.GetYear(t), 4, 0, 0, False) & NumberFormat(DateTime.GetMonth(t), 2, 0) & NumberFormat(DateTime.GetDayOfMonth(t), 2, 0) _
		& "-" & NumberFormat(DateTime.GetHour(t), 2, 0) & NumberFormat(DateTime.GetMinute(t), 2, 0) & NumberFormat(DateTime.GetSecond(t), 2, 0)
End Sub

Public Sub SafeName(Name As String) As String
	Dim sb As StringBuilder
	sb.Initialize
	For i = 0 To Name.Length - 1
		Dim c As Char = Name.CharAt(i)
		If IsLetterOrDigit(c) Or c = " " Or c = "-" Or c = "_" Or c = "." Or c = "(" Or c = ")" Then sb.Append(c)
	Next
	Dim s As String = sb.ToString.Trim
	If s.ToLowerCase.EndsWith(".json") Then s = s.SubString2(0, s.Length - 5)
	If s.Length > 80 Then s = s.SubString2(0, 80)
	If s = "" Then s = "settings"
	Return s
End Sub

Private Sub IsLetterOrDigit(C As Char) As Boolean
	Dim n As Int = Asc(C)
	Return (n >= 48 And n <= 57) Or (n >= 65 And n <= 90) Or (n >= 97 And n <= 122)
End Sub

'Writes S as "<stamp>-<tag>.json" into Folder and returns the file name.
Public Sub WriteState(Folder As String, Tag As String, S As DspState) As String
	Dim name As String = Stamp & "-" & SafeName(Tag) & ".json"
	Dim gen As JSONGenerator
	gen.Initialize(Model.ToJson(S, ChannelNames, InputNames))
	File.WriteString(Dir(Folder), name, gen.ToPrettyString(2))
	AppLog.Info("saved " & Folder & "/" & name)
	If Tag = "auto" Then PruneAutoBackups
	Return name
End Sub

Private Sub PruneAutoBackups
	Dim autos As List
	autos.Initialize
	For Each f As String In File.ListFiles(Dir(BACKUPS))
		If f.EndsWith("-auto.json") Then autos.Add(f)
	Next
	autos.Sort(True) 'names start with a timestamp
	Do While autos.Size > MAX_AUTO_BACKUPS
		File.Delete(Dir(BACKUPS), autos.Get(0))
		autos.RemoveAt(0)
	Loop
End Sub

'All settings files, newest first: List of Map (folder, name).
Public Sub ListFiles As List
	Dim all As List
	all.Initialize
	For Each folder As String In Array As String(BACKUPS, EXPORTS)
		For Each f As String In File.ListFiles(Dir(folder))
			If f.ToLowerCase.EndsWith(".json") Then all.Add(CreateMap("folder": folder, "name": f, "sort": f & "|" & folder))
		Next
	Next
	'sort by name descending: names start with yyyyMMdd-HHmmss (imported files may not)
	Dim keys As List
	keys.Initialize
	For Each m As Map In all
		keys.Add(m.Get("sort"))
	Next
	keys.Sort(False)
	Dim out As List
	out.Initialize
	For Each k As String In keys
		For Each m As Map In all
			Dim sk As String = m.Get("sort")
			If sk = k Then
				out.Add(m)
				Exit
			End If
		Next
	Next
	Return out
End Sub

'Parses a settings file's text. Check Model.LastError when the result is not initialized.
Public Sub ParseSettings(Text As String) As DspState
	Dim bad As DspState
	Try
		Dim jp As JSONParser
		jp.Initialize(Text)
		Dim m As Map = jp.NextObject
		Return Model.FromJson(m)
	Catch
		Model.LastError = "not a JSON settings file: " & LastException.Message
		Return bad
	End Try
End Sub
