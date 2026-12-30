B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=13.1
@EndOfDesignText@
#Region Shared Files
#CustomBuildAction: folders ready, %WINDIR%\System32\Robocopy.exe,"..\..\Shared Files" "..\Files"
'Ctrl + click to sync files: ide://run?file=%WINDIR%\System32\Robocopy.exe&args=..\..\Shared+Files&args=..\Files&FilesSync=True
#End Region

'SixTen - phone remote for the B4 Audio SixTen car DSP.
'
'The whole UI is built in code (no designer layouts). It mirrors the PC tool's GUI:
'edits go into a DRAFT; Apply sends the differences one small set command at a time and
'verifies them by reading back. Optional auto-apply after a countdown, except that a gain
'increase over 6 dB or an unmute always waits for an explicit Apply. MUTE ALL jumps the
'queue. Nothing is ever dropped silently: on failure the edit stays in the change list.
'
'Layout rule: every size is computed from Root / pnlBody sizes and passed explicitly. Never
'read the Width/Height of a ScrollView's inner panel: on B4A it is -1 (match parent) until
'laid out, and negative sizes mean MATCH_PARENT / WRAP_CONTENT to Android.
'Portrait and landscape are both supported; the UI is rebuilt on resize, keeping the draft,
'the current tab and the scroll position.

Sub Class_Globals
	Type BoundView (Path As String, View As B4XView, Kind As String)

	Private Root As B4XView
	Private xui As XUI
	Private Transport As BleTransport
	Private Link As DspLink
	Private Dev As DspDevice
	Private Draft As DspState
	Private HasDraft As Boolean
	Private DraftSource As String = ""
	Private Bound As List
	Private Dialog As B4XDialog

	Private pnlHeader, pnlTabs, pnlBody, pnlToast As B4XView
	Private lblToast As B4XView
	Private lblDot, lblStatus, lblBusy, pbBack, pbFill As B4XView
	Private btnMute, btnApply, btnChanges, btnDiscard, btnAuto, btnNote As B4XView
	Private TabButtons As Map
	Private CurrentTab As String = "channels"
	Private sv As B4XView
	Private Inner As B4XView
	Private InnerW As Int 'content width; the B4A inner panel reports -1 (match parent) until laid out
	Private ColX As Int 'current column inside Inner (two-column and capped layouts)
	Private ColW As Int
	Private PY As Int
	Private CardTop As Int
	Private CardPanel As B4XView
	Private Built As Boolean
	Private Landscape As Boolean

	Private EqGraph As GraphView
	Private XoGraph As GraphView
	Private EqCh As Int = 0 '-1 = input EQ
	Private SelBand As Int = -1
	Private Dragging As Boolean
	Private DragSelChanged As Boolean
	Private RewPreview As Map
	Private RewCh As Int
	Private RewName As String

	Private CountdownTimer As Timer
	Private Deadline As Long
	Private Applying As Boolean
	Private BusyText As String = ""
	Private ProgDone, ProgTotal As Int
	Private ProgText As String = ""
	Private Reconnecting As Boolean
	Private UserClosed As Boolean
	Private ScanResults As List
	Private TestLines As List
	Private ToastSession As Int
	Private FirstReadDone As Boolean
	Private PwShown As Boolean
	Private TestSavedDraft As DspState
	Private PwValue As String = ""

	#If B4A
	Private rp As RuntimePermissions
	Private cc As ContentChooser
	#End If

	Private Const C_BG As Int = 0xFF121418
	Private Const C_CARD As Int = 0xFF1E232A
	Private Const C_FIELD As Int = 0xFF2B323C
	Private Const C_TEXT As Int = 0xFFE8ECF0
	Private Const C_MUTED As Int = 0xFF9AA4AF
	Private Const C_ACCENT As Int = 0xFF3D8BFD
	Private Const C_OK As Int = 0xFF2EA043
	Private Const C_WARN As Int = 0xFFE3A008
	Private Const C_DANGER As Int = 0xFFD9443B
	Private Const C_TAB As Int = 0xFF1A1F25
	Private Const MAX_COL As Int = 680 'dip; wider screens centre a single column
	Private Const APP_VERSION As String = "1.0.0" 'matches the PC tool
End Sub

Public Sub Initialize
	B4XPages.GetManager.LogEvents = False
End Sub

Private Sub B4XPage_Created (Root1 As B4XView)
	Root = Root1
	Root.Color = C_BG
	Model.Init
	EqMath.Init
	AppFiles.Init
	AppLog.Verbose = AppFiles.GetBool("verbose_log")
	#If B4A
	ApplyOrientation
	#End If
	#If B4A
	Dim sz0() As Int = ContentSize
	AppLog.Info("start-up: content " & sz0(0) & " x " & sz0(1) & ", root " & Root.Width & " x " & Root.Height)
	#End If
	Bound.Initialize
	ScanResults.Initialize
	TestLines.Initialize
	TabButtons.Initialize
	Transport.Initialize(Me, "Ble")
	Link.Initialize(Me, "Link", Transport)
	Dev.Initialize(Me, "Dev", Link)
	Dialog.Initialize(Root)
	Dialog.BackgroundColor = C_CARD
	Dialog.ButtonsColor = C_CARD
	Dialog.BorderColor = C_FIELD
	Dialog.TitleBarColor = C_ACCENT
	CountdownTimer.Initialize("CountdownTimer", 100)
	CountdownTimer.Enabled = True
	If Root.Width > 0 And Root.Height > 0 Then BuildSkeleton
	AppLog.Info("SixTen app started")
	Startup
End Sub

'B4i and B4J raise this on rotation / window resize.
Private Sub B4XPage_Resize (Width As Int, Height As Int)
	BuildSkeleton
End Sub

'B4A: Main calls this after a rotation (the activity is not recreated, see the manifest).
#If B4A
'B4XPages on Android doesn't resize pages when the phone rotates, and the configuration-change
'event isn't dependable, so watch the activity's size instead. Only a WIDTH change rebuilds
'(rotation); the soft keyboard changes only the height and must not tear down an open dialog.
Private Sub CheckHostSize
	If Built = False Then Return
	If Dialog.IsInitialized And Dialog.Visible Then Return
	Dim sz() As Int = ContentSize
	Dim w As Int = sz(0)
	Dim h As Int = sz(1)
	If w <= 0 Or h <= 0 Or w = Root.Width Then Return
	Dim act As Activity = B4XPages.GetNativeParent(Me)
	AppLog.Info("screen is now " & w & " x " & h & " (activity reports " & act.Width & " x " & act.Height & "); rebuilding the layout")
	act.Width = w   'keep B4A's own idea of the activity size in step (it never updates on its own)
	act.Height = h
	HostResized(w, h)
End Sub

'The real, current size of the app's content area in pixels. Activity.Width/Height only hold the
'size the activity was created with, so they never change when the phone rotates.
Private Sub ContentSize As Int()
	Try
		Dim ctxt As JavaObject
		ctxt.InitializeContext
		Dim content As JavaObject = ctxt.RunMethodJO("getWindow", Null).RunMethodJO("getDecorView", Null) _
			.RunMethodJO("findViewById", Array(16908290)) 'android.R.id.content
		Return Array As Int(content.RunMethod("getWidth", Null), content.RunMethod("getHeight", Null))
	Catch
		Return Array As Int(0, 0)
	End Try
End Sub

'Screen orientation setting: auto (follow the phone), portrait or landscape.
Private Sub ApplyOrientation
	Dim ph As Phone
	Select AppFiles.Settings.GetDefault("orientation", "auto")
		Case "portrait"
			ph.SetScreenOrientation(1)
		Case "landscape"
			ph.SetScreenOrientation(0)
		Case Else
			ph.SetScreenOrientation(-1)
	End Select
End Sub
#End If

Public Sub HostResized(Width As Int, Height As Int)
	If Width <= 0 Or Height <= 0 Then Return
	If Built And Width = Root.Width And Height = Root.Height Then Return
	Root.SetLayoutAnimated(0, 0, 0, Width, Height)
	BuildSkeleton
End Sub

' --- view factories (views must be created in this class so their events arrive here) --------

Private Sub MkLabel(Text As String, Size As Float, Color As Int, Bold As Boolean) As B4XView
	Dim l As Label
	l.Initialize("")
	#If B4i
	l.Multiline = True
	#Else If B4J
	l.WrapText = True
	#End If
	Dim x As B4XView = l
	x.Text = Text
	x.TextColor = Color
	If Bold Then x.Font = xui.CreateDefaultBoldFont(Size) Else x.Font = xui.CreateDefaultFont(Size)
	x.SetTextAlignment("CENTER", "LEFT")
	Return x
End Sub

Private Sub MkButton(Text As String, Tag As String, Bg As Int, Fg As Int) As B4XView
	Dim b As Button
	#If B4A
	b.Initialize("btn")
	b.Padding = Array As Int(2dip, 0, 2dip, 0)
	Dim jo As JavaObject = b
	jo.RunMethod("setAllCaps", Array(False))
	jo.RunMethod("setMinHeight", Array(0))
	jo.RunMethod("setMinimumHeight", Array(0))
	jo.RunMethod("setMinWidth", Array(0))
	jo.RunMethod("setMinimumWidth", Array(0))
	#Else If B4i
	b.InitializeCustom("btn", Fg, C_MUTED)
	#Else If B4J
	b.Initialize("btn")
	#End If
	Dim x As B4XView = b
	x.Text = Text
	x.Tag = Tag
	x.Font = xui.CreateDefaultFont(14)
	x.TextColor = Fg
	x.SetColorAndBorder(Bg, 0, 0, 6dip)
	#If B4J
	Dim ins As JavaObject
	ins.InitializeNewInstance("javafx.geometry.Insets", Array(0.0, 2.0, 0.0, 2.0))
	Dim jb As JavaObject = b
	jb.RunMethod("setPadding", Array(ins))
	jb.RunMethod("setMinSize", Array(0.0, 0.0))
	#End If
	Return x
End Sub

Private Sub MkScroll(W As Int, H As Int) As B4XView
	#If B4A
	Dim s As ScrollView
	s.Initialize(H)
	#Else If B4i
	Dim s As ScrollView
	s.Initialize("sv", W, H)
	#Else If B4J
	Dim s As ScrollPane
	s.Initialize("sv")
	s.SetHScrollVisibility("NEVER")
	s.SetVScrollVisibility("NEVER") 'phones have overlay scroll bars; keep the B4J width identical
	#End If
	Return s
End Sub

Private Sub StyleButton(B As B4XView, Bg As Int, Fg As Int, Border As Int)
	If Border <> 0 Then B.SetColorAndBorder(Bg, 2dip, Border, 6dip) Else B.SetColorAndBorder(Bg, 0, 0, 6dip)
	B.TextColor = Fg
End Sub

'Rough height of wrapped text (no cross-platform text measuring for labels).
Private Sub TextHeight(Text As String, W As Int, Size As Float) As Int
	Dim charW As Float = Size * 0.56 * 1dip
	Dim perLine As Int = Max(8, Floor(W / charW))
	Dim lines As Int = 0
	For Each para As String In Regex.Split(Chr(10), Text)
		lines = lines + Max(1, Ceil(para.Length / perLine))
	Next
	Return lines * Size * 1.45 * 1dip + 6dip
End Sub

' --- layout skeleton: header (always visible), tabs, body -------------------------------------

Private Sub TabIds As String()
	Return Array As String("channels", "xover", "eq", "mixer", "memory", "align", "files", "settings", "more")
End Sub

Private Sub TabTitles As String()
	Return Array As String("Channels", "X-over", "EQ", "Mixer", "Memory", "Align", "Files", "Settings", "More")
End Sub

Private Sub BuildSkeleton
	If Root.Width <= 0 Or Root.Height <= 0 Then Return
	Root.RemoveAllViews
	Dim w As Int = Root.Width
	Dim h As Int = Root.Height
	Landscape = w > h
	Dim headerH As Int
	pnlHeader = xui.CreatePanel("")
	pnlHeader.Color = C_TAB
	lblDot = xui.CreatePanel("")
	lblStatus = MkLabel("Starting", 14, C_TEXT, True)
	btnMute = MkButton("MUTE ALL", "mute", C_DANGER, xui.Color_White)
	btnMute.Font = xui.CreateDefaultBoldFont(14)
	lblBusy = MkLabel("", 12, C_MUTED, False)
	pbBack = xui.CreatePanel("")
	pbBack.Color = C_FIELD
	pbFill = xui.CreatePanel("")
	pbFill.Color = C_ACCENT
	btnApply = MkButton("Apply", "apply", C_ACCENT, xui.Color_White)
	btnApply.Font = xui.CreateDefaultBoldFont(14)
	btnChanges = MkButton("Changes", "changes", C_FIELD, C_TEXT)
	btnDiscard = MkButton("Undo all", "undo", C_FIELD, C_TEXT)
	btnAuto = MkButton("Auto: off", "auto", C_FIELD, C_TEXT)
	btnNote = MkButton("", "cancelcd", C_TAB, C_WARN)
	btnNote.Font = xui.CreateDefaultFont(12)
	If Landscape Then
		'one row of status + buttons, one row of busy text + note
		headerH = 74dip
		Root.AddView(pnlHeader, 0, 0, w, headerH)
		Dim statusW As Int = Min(340dip, w * 0.34)
		pnlHeader.AddView(lblDot, 12dip, 17dip, 12dip, 12dip)
		pnlHeader.AddView(lblStatus, 30dip, 4dip, statusW - 30dip, 38dip)
		Dim bx As Int = statusW + 6dip
		Dim bw As Int = (w - bx - 12dip - 4 * 6dip) / 5
		Dim btns() As B4XView = Array As B4XView(btnApply, btnChanges, btnDiscard, btnAuto, btnMute)
		For i = 0 To 4
			pnlHeader.AddView(btns(i), bx + i * (bw + 6dip), 5dip, bw, 36dip)
		Next
		pnlHeader.AddView(lblBusy, 12dip, 46dip, w / 2 - 18dip, 20dip)
		pnlHeader.AddView(btnNote, w / 2, 45dip, w / 2 - 12dip, 22dip)
		pnlHeader.AddView(pbBack, 0, headerH - 3dip, w, 3dip)
		pbBack.AddView(pbFill, 0, 0, 0, 3dip)
	Else
		headerH = 138dip
		Root.AddView(pnlHeader, 0, 0, w, headerH)
		pnlHeader.AddView(lblDot, 12dip, 18dip, 12dip, 12dip)
		pnlHeader.AddView(lblStatus, 30dip, 4dip, w - 30dip - 132dip, 40dip)
		pnlHeader.AddView(btnMute, w - 126dip, 6dip, 118dip, 36dip)
		pnlHeader.AddView(lblBusy, 12dip, 44dip, w - 24dip, 20dip)
		pnlHeader.AddView(pbBack, 12dip, 66dip, w - 24dip, 3dip)
		pbBack.AddView(pbFill, 0, 0, 0, 3dip)
		Dim bw As Int = (w - 24dip - 3 * 6dip) / 4
		Dim btns() As B4XView = Array As B4XView(btnApply, btnChanges, btnDiscard, btnAuto)
		For i = 0 To 3
			pnlHeader.AddView(btns(i), 12dip + i * (bw + 6dip), 74dip, bw, 38dip)
		Next
		pnlHeader.AddView(btnNote, 12dip, 114dip, w - 24dip, 22dip)
	End If

	'tabs: one row in landscape, two rows in portrait
	Dim ids() As String = TabIds
	Dim titles() As String = TabTitles
	Dim perRow As Int = ids.Length
	If Landscape = False Then perRow = 5
	Dim rows As Int = Ceil(ids.Length / perRow)
	Dim tabH As Int = 34dip
	Dim tabsH As Int = rows * (tabH + 2dip) + 4dip
	pnlTabs = xui.CreatePanel("")
	pnlTabs.Color = C_TAB
	Root.AddView(pnlTabs, 0, headerH, w, tabsH)
	TabButtons.Clear
	Dim tw As Int = (w - 8dip) / perRow
	For i = 0 To ids.Length - 1
		Dim tb As B4XView = MkButton(titles(i), "tab|" & ids(i), C_TAB, C_MUTED)
		tb.Font = xui.CreateDefaultFont(13)
		Dim r As Int = Floor(i / perRow)
		Dim c As Int = i Mod perRow
		pnlTabs.AddView(tb, 4dip + c * tw, 2dip + r * (tabH + 2dip), tw - 3dip, tabH)
		TabButtons.Put(ids(i), tb)
	Next
	pnlBody = xui.CreatePanel("")
	pnlBody.Color = C_BG
	Dim top As Int = headerH + tabsH
	Root.AddView(pnlBody, 0, top, w, h - top)

	pnlToast = xui.CreatePanel("")
	pnlToast.SetColorAndBorder(0xEE30363D, 1dip, C_FIELD, 10dip)
	lblToast = MkLabel("", 14, C_TEXT, False)
	lblToast.SetTextAlignment("CENTER", "CENTER")
	pnlToast.AddView(lblToast, 10dip, 4dip, w - 52dip, 40dip)
	Root.AddView(pnlToast, 16dip, h - 120dip, w - 32dip, 48dip)
	pnlToast.Visible = False
	Built = True
	ShowTab(CurrentTab)
	RefreshHeader
End Sub

' --- content builder (scrolling body) -----------------------------------------------------------

'A scroll view at X..X+W inside pnlBody. All sizes come from pnlBody, never from the inner panel.
Private Sub NewContent(X As Int, W As Int)
	sv = MkScroll(W, 100dip)
	pnlBody.AddView(sv, X, 0, W, pnlBody.Height)
	sv.Color = C_BG
	Inner = sv.ScrollViewInnerPanel
	InnerW = W
	#If B4J
	sv.ScrollViewContentWidth = W
	#End If
	Inner.Color = C_BG
	PY = 8dip
	SingleColumn
End Sub

'One column, centred and at most MAX_COL wide.
Private Sub SingleColumn
	ColW = Min(InnerW, MAX_COL * 1dip)
	ColX = (InnerW - ColW) / 2
End Sub

Private Sub EndContent
	sv.ScrollViewContentHeight = PY + 80dip
End Sub

'Content area of a card row: x from ColX + 16dip, width CW.
Private Sub CW As Int
	Return ColW - 32dip
End Sub

Private Sub CardBegin(Title As String)
	CardPanel = xui.CreatePanel("")
	CardPanel.SetColorAndBorder(C_CARD, 0, 0, 8dip)
	Inner.AddView(CardPanel, ColX + 6dip, PY, ColW - 12dip, 10dip)
	CardTop = PY
	PY = PY + 6dip
	If Title <> "" Then AddText(Title, 16, C_TEXT, True)
End Sub

Private Sub CardEnd
	PY = PY + 8dip
	CardPanel.Height = PY - CardTop
	PY = PY + 8dip
End Sub

Private Sub AddText(Text As String, Size As Float, Color As Int, Bold As Boolean) As B4XView
	Dim h As Int = TextHeight(Text, CW, Size)
	Dim l As B4XView = MkLabel(Text, Size, Color, Bold)
	l.SetTextAlignment("TOP", "LEFT")
	Inner.AddView(l, ColX + 16dip, PY, CW, h)
	PY = PY + h + 2dip
	Return l
End Sub

Private Sub AddHint(Text As String)
	AddText(Text, 13, C_MUTED, False)
End Sub

'Columns for one row: Weights are relative widths; returns a List of Int(2) {x, w}.
Private Sub Cols(Weights() As Float) As List
	Dim total As Float = 0
	For Each wt As Float In Weights
		total = total + wt
	Next
	Dim gap As Int = 4dip
	Dim avail As Int = CW - gap * (Weights.Length - 1)
	Dim out As List
	out.Initialize
	Dim x As Int = ColX + 16dip
	For Each wt As Float In Weights
		Dim w As Int = avail * wt / total
		out.Add(Array As Int(x, w))
		x = x + w + gap
	Next
	Return out
End Sub

Private Sub Put(V As B4XView, C As List, I As Int, H As Int)
	Dim xw() As Int = C.Get(I)
	Inner.AddView(V, xw(0), PY, xw(1), H)
End Sub

'Places V across columns First..Last of a Cols() row.
Private Sub PutSpan(V As B4XView, C As List, First As Int, Last As Int, H As Int)
	Dim a() As Int = C.Get(First)
	Dim b() As Int = C.Get(Last)
	Inner.AddView(V, a(0), PY, b(0) + b(1) - a(0), H)
End Sub

Private Sub RowLabel(Text As String) As B4XView
	Return MkLabel(Text, 13, C_MUTED, False)
End Sub

Private Sub SmallButton(Text As String, Tag As String) As B4XView
	Dim b As B4XView = MkButton(Text, Tag, C_FIELD, C_TEXT)
	b.Font = xui.CreateDefaultFont(13)
	Return b
End Sub

Private Sub Bind(Path As String, V As B4XView, Kind As String)
	Dim bv As BoundView
	bv.Initialize
	bv.Path = Path
	bv.View = V
	bv.Kind = Kind
	Bound.Add(bv)
End Sub

Private Sub FieldButton(Path As String, Kind As String, Tag As String) As B4XView
	Dim b As B4XView = MkButton("", Tag, C_FIELD, C_TEXT)
	b.Font = xui.CreateDefaultBoldFont(14)
	Bind(Path, b, Kind)
	Return b
End Sub

'A compact field for tables (smaller font).
Private Sub CellButton(Path As String, Kind As String, Tag As String) As B4XView
	Dim b As B4XView = FieldButton(Path, Kind, Tag)
	b.Font = xui.CreateDefaultFont(13)
	Return b
End Sub

' --- tabs ---------------------------------------------------------------------------------------

Private Sub ShowTab(Name As String)
	If Built = False Then Return
	Dim keepOffset As Int = 0
	If Name = CurrentTab And sv.IsInitialized Then keepOffset = sv.ScrollViewOffsetY
	CurrentTab = Name
	For Each k As String In TabButtons.Keys
		Dim tb As B4XView = TabButtons.Get(k)
		If k = Name Then StyleButton(tb, C_ACCENT, xui.Color_White, 0) Else StyleButton(tb, C_TAB, C_MUTED, 0)
	Next
	pnlBody.RemoveAllViews
	Bound.Clear
	Dim split As Boolean = Landscape And HasDraft And (Name = "eq" Or Name = "xover")
	If split Then
		'graph left (fixed), controls right (scrolling)
		Dim gw As Int = pnlBody.Width * 0.56
		NewContent(gw, pnlBody.Width - gw)
		If Name = "eq" Then
			BuildEqGraph(pnlBody, 6dip, 6dip, gw - 6dip, pnlBody.Height - 12dip)
		Else
			BuildXoGraph(pnlBody, 6dip, 6dip, gw - 6dip, pnlBody.Height - 12dip)
		End If
	Else
		NewContent(0, pnlBody.Width)
	End If
	Select Name
		Case "channels"
			BuildChannels
		Case "xover"
			BuildXover
		Case "eq"
			BuildEq
		Case "mixer"
			BuildMixer
		Case "memory"
			BuildMemory
		Case "align"
			BuildAlign
		Case "files"
			BuildFiles
		Case "settings"
			BuildSettings
		Case Else
			BuildMore
	End Select
	EndContent
	RefreshValues
	If keepOffset > 0 Then RestoreOffset(keepOffset)
End Sub

Private Sub RestoreOffset(Offset As Int)
	Dim target As B4XView = sv
	target.ScrollViewOffsetY = Offset
	Sleep(0) 'B4A applies the position only once the scroll view is laid out
	If target = sv Then target.ScrollViewOffsetY = Offset
End Sub

Private Sub Banner
	If Link.Ready Then Return
	If HasDraft = False Then Return
	CardBegin("")
	Dim t As String = "Not connected to the DSP. Your edits are kept as a draft and are sent when you press Apply after connecting."
	If DraftSource.StartsWith("file") Then t = "Showing " & DraftSource & ". " & t
	AddText(t, 13, C_WARN, False)
	CardEnd
End Sub

Private Sub NoSettingsCard
	CardBegin("No settings yet")
	AddHint("Connect to the DSP to read its settings (they're backed up automatically), or import a settings file from the Files tab.")
	Dim c As List = Cols(Array As Float(1, 1))
	Put(MkButton("Connect", "conn.connect", C_ACCENT, xui.Color_White), c, 0, 40dip)
	Put(MkButton("Choose DSP", "conn.scan", C_FIELD, C_TEXT), c, 1, 40dip)
	PY = PY + 44dip
	CardEnd
End Sub

'"CH3  Mid L", or just "CH3" when the channel has no name of its own.
Private Sub ChannelTitle(Ch As Int) As String
	Return Edits.ChannelLabel(Ch, AppFiles.ChannelNames)
End Sub

'Outputs of the model being shown: the draft's, else the DSP's, else a SixTen's.
Private Sub NumOutputs As Int
	If HasDraft Then Return Draft.Outputs.Size
	If Dev.HasState Then Return Dev.State.Outputs.Size
	If Dev.NOut > 0 Then Return Dev.NOut
	Return 10
End Sub

Private Sub ChColor(Ch As Int) As Int
	Return EqMath.ChannelColor(NumOutputs, Ch)
End Sub

'"" when the draft can be applied to the connected DSP, else why not.
Private Sub DraftMismatch As String
	If HasDraft = False Or Dev.HasState = False Then Return ""
	Dim why As String = Model.SameShape(Dev.State, Draft)
	If why = "" Then Return ""
	Return "the draft doesn't fit this " & Model.ModelName(Dev.State.Outputs.Size) & " (" & why & ")"
End Sub

' --- Channels ----------------------------------------------------------------------------------

Private Sub BuildChannels
	If HasDraft = False Then
		NoSettingsCard
		Return
	End If
	Dim twoCols As Boolean = Landscape And InnerW >= 700dip
	If twoCols Then
		ColX = 4dip
		ColW = InnerW - 8dip
	End If
	Banner
	CardBegin("Master")
	Dim c As List = Cols(Array As Float(1.1, 0.8, 1.7, 0.8, 1.9))
	Put(RowLabel("Volume"), c, 0, 40dip)
	Put(MkButton("-", "step|m.gain|-1", C_FIELD, C_TEXT), c, 1, 40dip)
	Put(FieldButton("m.gain", "gain", "num|m.gain"), c, 2, 40dip)
	Put(MkButton("+", "step|m.gain|1", C_FIELD, C_TEXT), c, 3, 40dip)
	Put(FieldButton("m.mute", "mute", "tog|m.mute"), c, 4, 40dip)
	PY = PY + 44dip
	Dim c2 As List = Cols(Array As Float(1))
	Put(LinkedButton, c2, 0, 36dip)
	PY = PY + 38dip
	AddHint("With Link L/R on, gain, mute, crossover, limiter and EQ edits on one channel are copied to its partner (1+2, 3+4, ...). Delay and phase are never linked.")
	CardEnd
	If twoCols Then
		'left channels in the left column, their right partners beside them
		Dim full As Int = InnerW
		Dim half As Int = (full - 8dip) / 2
		For pair = 0 To Draft.Outputs.Size / 2 - 1
			Dim top As Int = PY
			ColX = 4dip
			ColW = half
			ChannelCard(pair * 2)
			Dim leftEnd As Int = PY
			PY = top
			ColX = half + 4dip
			ChannelCard(pair * 2 + 1)
			PY = Max(PY, leftEnd)
		Next
		SingleColumn
	Else
		For ch = 0 To Draft.Outputs.Size - 1
			ChannelCard(ch)
		Next
	End If
	AddHint("Tap a value to type it. Orange outline = changed in the draft, not yet on the DSP. EQ, mixer, limiters and noise gate have their own tabs.")
End Sub

Private Sub LinkedButton As B4XView
	Dim linked As Boolean = AppFiles.GetBool("linked")
	Return MkButton(IIf(linked, "Link L/R pairs: ON", "Link L/R pairs: off"), "linked", C_FIELD, IIf(linked, C_OK, C_MUTED))
End Sub

Private Sub ChannelCard(Ch As Int)
	Dim p As String = "o" & Ch
	CardBegin(ChannelTitle(Ch))
	Dim r1 As List = Cols(Array As Float(1.1, 0.8, 1.7, 0.8, 1.9))
	Put(RowLabel("Gain"), r1, 0, 40dip)
	Put(MkButton("-", "step|" & p & ".gain|-0.5", C_FIELD, C_TEXT), r1, 1, 40dip)
	Put(FieldButton(p & ".gain", "gain", "num|" & p & ".gain"), r1, 2, 40dip)
	Put(MkButton("+", "step|" & p & ".gain|0.5", C_FIELD, C_TEXT), r1, 3, 40dip)
	Put(FieldButton(p & ".mute", "mute", "tog|" & p & ".mute"), r1, 4, 40dip)
	PY = PY + 44dip
	Put(RowLabel("Delay"), r1, 0, 40dip)
	Put(MkButton("-", "step|" & p & ".delay|-0.05", C_FIELD, C_TEXT), r1, 1, 40dip)
	Put(FieldButton(p & ".delay", "delay", "num|" & p & ".delay"), r1, 2, 40dip)
	Put(MkButton("+", "step|" & p & ".delay|0.05", C_FIELD, C_TEXT), r1, 3, 40dip)
	Put(FieldButton(p & ".phase", "phase", "tog|" & p & ".phase"), r1, 4, 40dip)
	PY = PY + 44dip
	For Each kind As String In Array As String("hpf", "lpf")
		Dim r2 As List = Cols(Array As Float(0.8, 0.9, 0.65, 1.5, 0.65, 1.2))
		Put(RowLabel(kind.ToUpperCase), r2, 0, 40dip)
		Put(FieldButton(p & "." & kind & ".on", "on", "tog|" & p & "." & kind & ".on"), r2, 1, 40dip)
		Put(MkButton("-", "fstep|" & p & "." & kind & ".freq|-1", C_FIELD, C_TEXT), r2, 2, 40dip)
		Put(FieldButton(p & "." & kind & ".freq", "freq", "num|" & p & "." & kind & ".freq"), r2, 3, 40dip)
		Put(MkButton("+", "fstep|" & p & "." & kind & ".freq|1", C_FIELD, C_TEXT), r2, 4, 40dip)
		Put(FieldButton(p & "." & kind & ".type", "type", "type|" & p & "." & kind & ".type"), r2, 5, 40dip)
		PY = PY + 44dip
	Next
	CardEnd
End Sub

' --- graphs ----------------------------------------------------------------------------------------

'Colour C mixed with the graph background (opaque, so thick curves don't show overlaps).
Private Sub Faint(C As Int, Amount As Float) As Int
	Dim bg As Int = 0xFF161B21
	Dim out As Int = 0xFF000000
	For Each sh As Int In Array As Int(16, 8, 0)
		Dim a As Int = Bit.And(Bit.ShiftRight(C, sh), 0xFF)
		Dim b As Int = Bit.And(Bit.ShiftRight(bg, sh), 0xFF)
		out = Bit.Or(out, Bit.ShiftLeft(Round(b + (a - b) * Amount), sh))
	Next
	Return out
End Sub

Private Sub BuildEqGraph(Parent As B4XView, X As Int, Y As Int, W As Int, H As Int)
	EqGraph.Initialize(Me, "EqGraph")
	EqGraph.Draggable = True
	EqGraph.AddTo(Parent, X, Y, W, H)
	DrawEqGraph
End Sub

Private Sub DrawEqGraph
	If EqGraph.IsInitialized = False Or HasDraft = False Then Return
	EqGraph.Clear
	EqGraph.HandleColor = C_ACCENT
	Dim bands As List = Edits.EqBandsOfChannel(Draft, EqCh)
	Dim mine() As Double = EqMath.EqCurve(bands)
	If EqCh >= 0 Then
		Dim o As DspOutput = Draft.Outputs.Get(EqCh)
		Dim xo() As Double = EqMath.XoCurve(o)
		Dim ein() As Double = EqMath.EqCurve(Draft.InputEq)
		Dim total(EqMath.N_POINTS) As Double
		For i = 0 To EqMath.N_POINTS - 1
			total(i) = xo(i) + ein(i) + mine(i)
		Next
		EqGraph.AddCurve(total, Faint(ChColor(EqCh), 0.4), 6dip, False)
	End If
	If Dev.HasState And Model.SameShape(Dev.State, Draft) = "" Then
		If Edits.EqDiffers(Dev.State, Draft, EqCh) Then
			EqGraph.AddCurve(EqMath.EqCurve(Edits.EqBandsOfChannel(Dev.State, EqCh)), C_MUTED, 2dip, True)
		End If
	End If
	If RewPreview.IsInitialized And RewCh = EqCh Then
		EqGraph.AddCurve(EqMath.EqCurve(RewPreview.Get("bands")), C_WARN, 2.5dip, True)
	End If
	EqGraph.AddCurve(mine, C_ACCENT, 2.5dip, False)
	For i = 0 To bands.Size - 1
		Dim b As EqBand = bands.Get(i)
		EqGraph.AddHandle(b.Freq, b.GainDb, Not(b.Bypass), i = SelBand)
	Next
	EqGraph.Draw
End Sub

Private Sub BuildXoGraph(Parent As B4XView, X As Int, Y As Int, W As Int, H As Int)
	XoGraph.Initialize(Me, "XoGraph")
	XoGraph.YMin = -36
	XoGraph.YMax = 6
	XoGraph.YStep = 6
	XoGraph.AddTo(Parent, X, Y, W, H)
	DrawXoGraph
End Sub

Private Sub DrawXoGraph
	If XoGraph.IsInitialized = False Or HasDraft = False Then Return
	XoGraph.Clear
	For ch = 0 To Draft.Outputs.Size - 1
		XoGraph.AddCurve(EqMath.XoCurve(Draft.Outputs.Get(ch)), ChColor(ch), 2.2dip, ch Mod 2 = 1)
	Next
	XoGraph.Draw
End Sub

'Portrait: the graph sits at the top of the scrolling content.
Private Sub InlineGraphHeight As Int
	Return Max(200dip, Min(320dip, pnlBody.Height * 0.42))
End Sub

' --- EQ --------------------------------------------------------------------------------------------

Private Sub EqName(Ch As Int) As String
	If Ch < 0 Then Return "Input (all channels)"
	Return ChannelTitle(Ch)
End Sub

Private Sub BuildEq
	If HasDraft = False Then
		NoSettingsCard
		Return
	End If
	Dim pre As String = Edits.EqPrefix(EqCh)
	Dim bands As List = Edits.EqBandsOfChannel(Draft, EqCh)
	If SelBand >= bands.Size Then SelBand = -1
	CardBegin("")
	Dim c As List = Cols(Array As Float(0.7, 3.6, 0.7))
	Put(MkButton("<", "eqch|-1", C_FIELD, C_TEXT), c, 0, 40dip)
	Dim chb As B4XView = MkButton(EqName(EqCh), "eqpick", C_FIELD, C_TEXT)
	chb.Font = xui.CreateDefaultBoldFont(14)
	Put(chb, c, 1, 40dip)
	Put(MkButton(">", "eqch|1", C_FIELD, C_TEXT), c, 2, 40dip)
	PY = PY + 44dip
	If Landscape = False Then
		Dim gh As Int = InlineGraphHeight
		BuildEqGraph(Inner, ColX + 10dip, PY, ColW - 20dip, gh)
		PY = PY + gh + 4dip
		AddText("Rotate the phone for a bigger graph.", 12, C_MUTED, False)
	End If
	AddHint("Drag a dot to change frequency and gain; tap a dot or a band number to select it. Solid: your draft. Dashed: the DSP now. Faint: overall response with crossover and input EQ.")
	CardEnd

	CardBegin(IIf(SelBand >= 0, "Band " & (SelBand + 1), "Selected band"))
	If SelBand < 0 Then
		AddHint("Tap a dot on the graph or a band number below.")
	Else
		Dim bp As String = pre & "." & SelBand
		Dim r As List = Cols(Array As Float(0.9, 0.7, 1.6, 0.7, 1.2))
		Put(RowLabel("Freq"), r, 0, 38dip)
		Put(MkButton("-", "fstep|" & bp & ".freq|-1", C_FIELD, C_TEXT), r, 1, 38dip)
		Put(FieldButton(bp & ".freq", "freq", "num|" & bp & ".freq"), r, 2, 38dip)
		Put(MkButton("+", "fstep|" & bp & ".freq|1", C_FIELD, C_TEXT), r, 3, 38dip)
		Put(FieldButton(bp & ".on", "on", "tog|" & bp & ".on"), r, 4, 38dip)
		PY = PY + 42dip
		Put(RowLabel("Gain"), r, 0, 38dip)
		Put(MkButton("-", "step|" & bp & ".gain|-0.5", C_FIELD, C_TEXT), r, 1, 38dip)
		Put(FieldButton(bp & ".gain", "eqgain", "num|" & bp & ".gain"), r, 2, 38dip)
		Put(MkButton("+", "step|" & bp & ".gain|0.5", C_FIELD, C_TEXT), r, 3, 38dip)
		Put(MkButton("0 dB", "set|" & bp & ".gain|0", C_FIELD, C_TEXT), r, 4, 38dip)
		PY = PY + 42dip
		Put(RowLabel("Q"), r, 0, 38dip)
		Put(MkButton("-", "qstep|" & bp & ".q|-1", C_FIELD, C_TEXT), r, 1, 38dip)
		Put(FieldButton(bp & ".q", "q", "num|" & bp & ".q"), r, 2, 38dip)
		Put(MkButton("+", "qstep|" & bp & ".q|1", C_FIELD, C_TEXT), r, 3, 38dip)
		Put(MkButton("4.32", "set|" & bp & ".q|4.32", C_FIELD, C_TEXT), r, 4, 38dip)
		PY = PY + 42dip
		AddHint("Q - is wider, + is narrower. 4.32 is the default (1/3 octave).")
	End If
	CardEnd

	CardBegin("Tools")
	Dim t As List = Cols(Array As Float(1, 1, 1))
	Put(SmallButton("Flatten", "eq.flat"), t, 0, 40dip)
	Put(SmallButton("Undo EQ edits", "eq.undo"), t, 1, 40dip)
	If EqCh >= 0 Then Put(SmallButton("Copy to CH" & (Bit.Xor(EqCh, 1) + 1), "eq.copy"), t, 2, 40dip)
	PY = PY + 44dip
	Dim t2 As List = Cols(Array As Float(1))
	Put(SmallButton("Import REW filters (.txt)...", "eq.rew"), t2, 0, 40dip)
	PY = PY + 44dip
	AddHint("REW: in the EQ window use 'Export filter settings as text'. Auto-EQ from a measurement is in the PC tool.")
	If RewPreview.IsInitialized And RewCh = EqCh Then
		Dim rb As List = RewPreview.Get("bands")
		AddText(rb.Size & " filters from " & RewName & " (orange dashed on the graph)", 14, C_WARN, True)
		Dim ws As List = RewPreview.Get("warnings")
		If ws.Size > 0 Then AddText("Warnings:" & Chr(10) & Model.JoinList(ws, Chr(10)), 12, C_WARN, False)
		Dim sb As StringBuilder
		sb.Initialize
		For Each b As EqBand In rb
			If sb.Length > 0 Then sb.Append(Chr(10))
			sb.Append(b.Freq & " Hz  " & Model.FmtDb(b.GainDb) & "  Q " & Model.FmtNum(b.Q))
		Next
		AddText(sb.ToString, 12, C_TEXT, False)
		Dim u As List = Cols(Array As Float(1.4, 1))
		Put(MkButton("Use these filters", "eq.rewuse", C_ACCENT, xui.Color_White), u, 0, 40dip)
		Put(SmallButton("Dismiss", "eq.rewdismiss"), u, 1, 40dip)
		PY = PY + 44dip
		AddHint("They fill this channel's bands (the rest flat at the default centres) in the draft only; the L/R partner is not changed.")
	End If
	CardEnd

	CardBegin("Bands")
	Dim hw() As Float = Array As Float(0.6, 1.3, 1.1, 1, 0.9)
	Dim h As List = Cols(hw)
	Put(RowLabel("#"), h, 0, 20dip)
	Put(RowLabel("Hz"), h, 1, 20dip)
	Put(RowLabel("dB"), h, 2, 20dip)
	Put(RowLabel("Q"), h, 3, 20dip)
	Put(RowLabel(""), h, 4, 20dip)
	PY = PY + 22dip
	For i = 0 To bands.Size - 1
		Dim bp2 As String = pre & "." & i
		Dim row As List = Cols(hw)
		Dim nb As B4XView = MkButton("" & (i + 1), "band|" & i, IIf(i = SelBand, C_ACCENT, C_FIELD), IIf(i = SelBand, xui.Color_White, C_MUTED))
		nb.Font = xui.CreateDefaultFont(13)
		Put(nb, row, 0, 34dip)
		Put(CellButton(bp2 & ".freq", "freqc", "num|" & bp2 & ".freq"), row, 1, 34dip)
		Put(CellButton(bp2 & ".gain", "eqgain", "num|" & bp2 & ".gain"), row, 2, 34dip)
		Put(CellButton(bp2 & ".q", "q", "num|" & bp2 & ".q"), row, 3, 34dip)
		Put(CellButton(bp2 & ".on", "eqon", "tog|" & bp2 & ".on"), row, 4, 34dip)
		PY = PY + 37dip
	Next
	CardEnd
End Sub

Private Sub EqGraph_Drag (Index As Int, Info As Map)
	If HasDraft = False Then Return
	Dim phase As String = Info.Get("phase")
	Dim bp As String = Edits.EqPrefix(EqCh) & "." & Index
	Select phase
		Case "down"
			Dragging = True
			DragSelChanged = Index <> SelBand
			SelBand = Index
			DrawEqGraph
		Case "move"
			Dim linked As Boolean = AppFiles.GetBool("linked")
			Edits.SetValue(Draft, bp & ".freq", Info.Get("freq"), linked)
			Edits.SetValue(Draft, bp & ".gain", Info.Get("gain"), linked)
			DrawEqGraph
			RefreshPrefix(bp & ".")
		Case "up"
			Dragging = False
			If DragSelChanged Then ShowTab("eq")
			DraftChanged
	End Select
End Sub

Private Sub PickEqChannel
	Dim opts As List
	opts.Initialize
	For ch = 0 To NumOutputs - 1
		opts.Add(ChannelTitle(ch))
	Next
	opts.Add(EqName(-1))
	Dim lt As B4XListTemplate
	lt.Initialize
	lt.Options = opts
	Dialog.Title = "EQ for"
	Wait For (Dialog.ShowTemplate(lt, "", "", "Cancel")) Complete (Result As Int)
	Dialog.Title = ""
	If Result <> xui.DialogResponse_Positive Then Return
	Dim idx As Int = opts.IndexOf(lt.SelectedItem)
	If idx < 0 Then Return
	If idx >= NumOutputs Then SetEqChannel(-1) Else SetEqChannel(idx)
End Sub

Private Sub SetEqChannel(Ch As Int)
	EqCh = Ch
	SelBand = -1
	ShowTab("eq")
End Sub

Private Sub EqTool(Action As String)
	If HasDraft = False Then Return
	Dim linked As Boolean = AppFiles.GetBool("linked")
	Dim pre As String = Edits.EqPrefix(EqCh)
	Select Action
		Case "eq.flat"
			Dim bands As List = Edits.EqBandsOfChannel(Draft, EqCh)
			For i = 0 To bands.Size - 1
				Edits.SetValue(Draft, pre & "." & i & ".gain", 0, linked)
			Next
		Case "eq.undo"
			If Dev.HasState = False Then
				Toast("Not connected: there is no DSP EQ to go back to.", "warn")
				Return
			End If
			Edits.SetBands(Draft, EqCh, Edits.EqBandsOfChannel(Dev.State, EqCh), False)
		Case "eq.copy"
			If EqCh < 0 Then Return
			Edits.SetBands(Draft, Bit.Xor(EqCh, 1), Edits.EqBandsOfChannel(Draft, EqCh), False)
			Toast("Copied to CH" & (Bit.Xor(EqCh, 1) + 1) & " in the draft.", "info")
		Case "eq.rewuse"
			If RewPreview.IsInitialized = False Then Return
			Edits.SetBands(Draft, EqCh, EqMath.FillBands(RewPreview.Get("bands")), False)
			Dim n As List = RewPreview.Get("bands")
			Toast(n.Size & " REW filters put into the draft for " & EqName(EqCh) & ". Review, then Apply.", "info")
			Dim none As Map
			RewPreview = none
		Case "eq.rewdismiss"
			Dim none2 As Map
			RewPreview = none2
	End Select
	ShowTab("eq")
	DraftChanged
End Sub

Private Sub ImportRew
	Wait For (PickTextFile("Choose a REW filter export (.txt)")) Complete (Text As String)
	If Text = "" Then Return
	ShowRewPreview(Text, "the file")
End Sub

Private Sub ShowRewPreview(Text As String, Name As String)
	Dim r As Map = EqMath.ParseRew(Text)
	If r.Get("ok") = False Then
		ShowError("REW filters not imported", r.Get("error"))
		Return
	End If
	RewPreview = r
	RewCh = EqCh
	RewName = Name
	ShowTab("eq")
	DrawEqGraph
	Dim ws As List = r.Get("warnings")
	If ws.Size > 0 Then Toast(ws.Size & " warning(s); see the EQ tab.", "warn")
End Sub

' --- Crossover ------------------------------------------------------------------------------------

Private Sub BuildXover
	If HasDraft = False Then
		NoSettingsCard
		Return
	End If
	CardBegin("Crossovers")
	If Landscape = False Then
		Dim gh As Int = InlineGraphHeight
		BuildXoGraph(Inner, ColX + 10dip, PY, ColW - 20dip, gh)
		PY = PY + gh + 4dip
		AddText("Rotate the phone for a bigger graph.", 12, C_MUTED, False)
	End If
	AddHint("Each channel's high-pass x low-pass response (standard filter shapes, for guidance). Colours follow the factory layout (front pairs blue, green, orange; rears purple/pink; centre cyan; sub red) and are only a guide; right channels dashed. Linkwitz-Riley pairs at the same frequency sum flat.")
	CardEnd
	CardBegin("")
	Dim hw() As Float = Array As Float(0.9, 0.75, 1.15, 1, 0.75, 1.15, 1)
	Dim h As List = Cols(hw)
	PutSpan(RowLabel("High-pass: on, Hz, type"), h, 1, 3, 20dip)
	PutSpan(RowLabel("Low-pass: on, Hz, type"), h, 4, 6, 20dip)
	PY = PY + 22dip
	For ch = 0 To Draft.Outputs.Size - 1
		Dim p As String = "o" & ch
		Dim r As List = Cols(hw)
		Dim nm As B4XView = MkLabel("CH" & (ch + 1), 13, ChColor(ch), True)
		Put(nm, r, 0, 36dip)
		Put(CellButton(p & ".hpf.on", "on", "tog|" & p & ".hpf.on"), r, 1, 36dip)
		Put(CellButton(p & ".hpf.freq", "freqc", "num|" & p & ".hpf.freq"), r, 2, 36dip)
		Put(CellButton(p & ".hpf.type", "type", "type|" & p & ".hpf.type"), r, 3, 36dip)
		Put(CellButton(p & ".lpf.on", "on", "tog|" & p & ".lpf.on"), r, 4, 36dip)
		Put(CellButton(p & ".lpf.freq", "freqc", "num|" & p & ".lpf.freq"), r, 5, 36dip)
		Put(CellButton(p & ".lpf.type", "type", "type|" & p & ".lpf.type"), r, 6, 36dip)
		PY = PY + 40dip
	Next
	AddHint("Frequencies in Hz. Tap to type; the type opens a list. The Channels tab has the same controls with +/- steps.")
	CardEnd
End Sub

' --- Mixer ----------------------------------------------------------------------------------------

Private Sub BuildMixer
	If HasDraft = False Then
		NoSettingsCard
		Return
	End If
	ColX = 0
	ColW = InnerW
	CardBegin("Input to output mixer (0-100)")
	Dim names As List = AppFiles.InputNames
	Dim nIn As Int = Model.N_INPUTS
	Dim o0 As DspOutput = Draft.Outputs.Get(0)
	nIn = o0.Mix.Size
	Dim w(nIn + 1) As Float
	w(0) = 1.7
	For i = 1 To nIn
		w(i) = 1
	Next
	Dim h As List = Cols(w)
	For i = 0 To nIn - 1
		Dim l As B4XView = MkLabel(names.Get(i), 11, C_MUTED, False)
		l.SetTextAlignment("BOTTOM", "CENTER")
		Put(l, h, i + 1, 32dip)
	Next
	PY = PY + 34dip
	For ch = 0 To Draft.Outputs.Size - 1
		Dim r As List = Cols(w)
		Dim nm As B4XView = MkLabel(ChannelTitle(ch).Replace("  ", " "), 11, ChColor(ch), False)
		Put(nm, r, 0, 36dip)
		For i = 0 To nIn - 1
			Put(CellButton("x" & ch & "." & i, "mix", "num|x" & ch & "." & i), r, i + 1, 36dip)
		Next
		PY = PY + 39dip
	Next
	AddHint("How much of each input goes into each output: 0 = none, 100 = full. Tap a cell to type a value. IN1-IN6 are the wired inputs, BT L/R the Bluetooth audio; rename them on the Settings tab. The mixer is shared by all memories.")
	CardEnd
	SingleColumn
End Sub

' --- Settings: noise gate, source level, limiters, names -------------------------------------------

Private Sub BuildSettings
	#If B4A
	CardBegin("Screen")
	Dim co As List = Cols(Array As Float(1))
	Dim orient As String = AppFiles.Settings.GetDefault("orientation", "auto")
	Dim olabel As String = "Screen: follow the phone (auto-rotate)"
	If orient = "portrait" Then olabel = "Screen: always portrait"
	If orient = "landscape" Then olabel = "Screen: always landscape"
	Put(MkButton(olabel & "  (tap to change)", "orient", C_FIELD, C_TEXT), co, 0, 40dip)
	PY = PY + 44dip
	AddHint("Landscape gives the EQ and crossover graphs the most room.")
	CardEnd
	#End If
	If HasDraft Then
		CardBegin("Noise gate")
		Dim c As List = Cols(Array As Float(1.2, 0.7, 1.6, 0.7))
		Put(FieldButton("ng.on", "on", "tog|ng.on"), c, 0, 40dip)
		Put(MkButton("-", "step|ng.thr|-1", C_FIELD, C_TEXT), c, 1, 40dip)
		Put(FieldButton("ng.thr", "ngthr", "num|ng.thr"), c, 2, 40dip)
		Put(MkButton("+", "step|ng.thr|1", C_FIELD, C_TEXT), c, 3, 40dip)
		PY = PY + 44dip
		AddHint("Threshold -120 to -60 dB. Shared by all memories.")
		CardEnd
		CardBegin("Source level")
		Dim c2 As List = Cols(Array As Float(1.2, 0.7, 1.6, 0.7))
		Put(RowLabel("Attenuation"), c2, 0, 40dip)
		Put(MkButton("-", "step|src|-1", C_FIELD, C_TEXT), c2, 1, 40dip)
		Put(FieldButton("src", "num", "num|src"), c2, 2, 40dip)
		Put(MkButton("+", "step|src|1", C_FIELD, C_TEXT), c2, 3, 40dip)
		PY = PY + 44dip
		AddHint("Main source attenuation 0-100 (the old app's Route screen; units unknown). Shared by all memories.")
		CardEnd
		CardBegin("Limiters")
		Dim hw() As Float = Array As Float(1.6, 1, 1, 1)
		Dim h As List = Cols(hw)
		Put(RowLabel("Channel"), h, 0, 20dip)
		Put(RowLabel("Threshold"), h, 1, 20dip)
		Put(RowLabel("Attack"), h, 2, 20dip)
		Put(RowLabel("Release"), h, 3, 20dip)
		PY = PY + 22dip
		For ch = 0 To Draft.Outputs.Size - 1
			Dim p As String = "o" & ch
			Dim r As List = Cols(hw)
			Put(MkLabel(ChannelTitle(ch), 12, C_TEXT, False), r, 0, 36dip)
			Put(CellButton(p & ".lim.thr", "thr", "num|" & p & ".lim.thr"), r, 1, 36dip)
			Put(CellButton(p & ".lim.atk", "atk", "num|" & p & ".lim.atk"), r, 2, 36dip)
			Put(CellButton(p & ".lim.rel", "rel", "num|" & p & ".lim.rel"), r, 3, 36dip)
			PY = PY + 40dip
		Next
		AddHint("Threshold -60 to +6 dB, attack 0-200 ms, release 0-990 ms. With Link L/R on, edits copy to the partner. Limiters are stored per memory.")
		CardEnd
	Else
		NoSettingsCard
	End If
	PasswordCard

	CardBegin("Channel names")
	AddHint("Labels only; nothing is sent to the DSP. Saved in exported files as channel_names, like the PC tool.")
	Dim names As List = AppFiles.ChannelNames
	For ch = 0 To NumOutputs - 1
		Dim r2 As List = Cols(Array As Float(0.8, 3))
		Put(RowLabel("CH" & (ch + 1)), r2, 0, 38dip)
		Put(MkButton(names.Get(ch), "name|" & ch, C_FIELD, C_TEXT), r2, 1, 38dip)
		PY = PY + 42dip
	Next
	CardEnd
	CardBegin("Input names")
	AddHint("Shown on the Mixer tab; saved in exported files as input_names.")
	Dim inames As List = AppFiles.InputNames
	Dim raw() As String = Array As String("IN1", "IN2", "IN3", "IN4", "IN5", "IN6", "BT L", "BT R")
	For i = 0 To Model.N_INPUTS - 1
		Dim r3 As List = Cols(Array As Float(0.8, 3))
		Put(RowLabel(raw(i)), r3, 0, 38dip)
		Put(MkButton(inames.Get(i), "iname|" & i, C_FIELD, C_TEXT), r3, 1, 38dip)
		PY = PY + 42dip
	Next
	CardEnd
End Sub

Private Sub PasswordCard
	CardBegin("DSP password")
	AddHint("The DSP doesn't enforce this; only the vendor phone app asks for it. After a factory reset it's usually 000000.")
	Dim online As Boolean = Link.Ready And Applying = False
	Dim c As List = Cols(Array As Float(2, 1))
	Dim shown As String = "******"
	If PwShown And PwValue <> "" Then shown = PwValue
	Dim l As B4XView = MkLabel("Password:  " & shown, 15, IIf(online, C_TEXT, C_MUTED), True)
	Put(l, c, 0, 40dip)
	Dim sb As B4XView = MkButton(IIf(PwShown, "Hide", "Show"), "pw.show", C_FIELD, IIf(online, C_TEXT, C_MUTED))
	sb.Enabled = online
	Put(sb, c, 1, 40dip)
	PY = PY + 44dip
	Dim c2 As List = Cols(Array As Float(1, 1))
	Dim ch As B4XView = MkButton("Change...", "pw.change", C_FIELD, IIf(online, C_TEXT, C_MUTED))
	ch.Enabled = online
	Put(ch, c2, 0, 40dip)
	Dim rs As B4XView = MkButton("Reset to 000000", "pw.reset", C_FIELD, IIf(online, C_TEXT, C_MUTED))
	rs.Enabled = online
	Put(rs, c2, 1, 40dip)
	PY = PY + 44dip
	If online = False Then AddHint("Connect to the DSP to show or change it.")
	CardEnd
End Sub

Private Sub PasswordShow
	If PwShown Then
		PwShown = False
		ShowTab(CurrentTab)
		Return
	End If
	If Link.Ready = False Or Applying Then Return
	Applying = True
	SetBusy("Reading the password")
	Wait For (Dev.PasswordGet) Complete (R As OpResult)
	Applying = False
	SetBusy("")
	If R.Ok = False Then
		ShowError("Password not read", R.Msg)
		Return
	End If
	PwValue = R.Msg
	PwShown = True
	ShowTab(CurrentTab)
End Sub

Private Sub AskText(Title As String, Initial As String) As ResumableSub
	Dim it As B4XInputTemplate
	it.Initialize
	it.lblTitle.Text = Title
	it.Text = Initial
	Wait For (Dialog.ShowTemplate(it, "OK", "", "Cancel")) Complete (Result As Int)
	If Result <> xui.DialogResponse_Positive Then Return Null
	Return it.Text
End Sub

Private Sub PasswordChange(Reset As Boolean)
	If Link.Ready = False Or Applying Then Return
	Dim pw As String = Model.DEFAULT_PASSWORD
	If Reset Then
		Wait For (Confirm("Reset the DSP password?", "Set the password to 000000 (the factory default)? Only the vendor app uses it.", "Reset")) Complete (Ok As Boolean)
		If Ok = False Then Return
	Else
		Wait For (AskText("New password (1 to 6 letters, digits or symbols)", "")) Complete (P1 As Object)
		If P1 = Null Then Return
		pw = P1
		Dim why As String = Model.CheckPassword(pw)
		If why <> "" Then
			ShowError("Password not changed", why)
			Return
		End If
		Wait For (AskText("Type the new password again", "")) Complete (P2 As Object)
		If P2 = Null Then Return
		Dim again As String = P2
		If again <> pw Then
			ShowError("Password not changed", "The two entries don't match.")
			Return
		End If
	End If
	Applying = True
	SetBusy("Setting the password")
	Wait For (Dev.PasswordSet(pw)) Complete (R As OpResult)
	Applying = False
	SetBusy("")
	If R.Ok Then
		PwValue = pw
		Toast("Password set to " & pw & " and verified by reading it back.", "info")
	Else
		ShowError("Password not changed", R.Msg)
	End If
	ShowTab(CurrentTab)
End Sub

' --- genre presets (the PC GUI's genreDialog + App.genre_presets) -----------------------------

Private Sub GenreDialog
	If Link.Ready = False Or Applying Or Dev.HasState = False Then
		Toast("Connect to the DSP first (and wait for it to finish what it's doing).", "warn")
		Return
	End If
	If CurrentChanges.Size > 0 Then
		Toast("Apply or discard your unsent changes first.", "warn")
		Return
	End If
	Dim plan As List = Genres.DefaultPlan
	Dim w As Int = Min(Root.Width - 24dip, IIf(Landscape, 780dip, 480dip))
	Dim maxH As Int = Root.Height - 100dip 'title bar and buttons
	Dim pnl As B4XView = xui.CreatePanel("")
	pnl.SetLayoutAnimated(0, 0, 0, w, 100dip)
	pnl.Color = C_CARD
	Dim intro As String = "Each preset is memory 1's tuning plus a gentle tone curve on the input EQ; channel gains are lowered by the curve's largest boost so nothing gets louder."
	Dim hint As String = "Each memory's current contents are backed up first (Files tab), and your live settings are put back afterwards. It takes a minute or two."
	Dim rows As List
	rows.Initialize
	For pIdx = 0 To plan.Size - 1
		Dim item() As Object = plan.Get(pIdx)
		Dim mem As Int = item(0)
		Dim g As String = item(1)
		Dim cur As String = Dev.State.PresetNames.GetDefault(mem + 1, "")
		rows.Add(Array(g, $"${g}: memory ${mem} (now '${cur}'), gains -${Model.FmtNum(Genres.TrimDb(Genres.Filters(g)))} dB"$))
	Next
	Dim fs As Float = IIf(Landscape, 12, 13)
	Dim tx As Int
	Dim tw As Int
	Dim ty As Int = 6dip
	Dim gx, gy, gw, gh As Int
	If Landscape Then
		gx = 6dip
		gy = 6dip
		gw = w * 0.46
		tx = gx + gw + 10dip
		tw = w - tx - 8dip
	Else
		tx = 10dip
		tw = w - 20dip
	End If
	ty = AddDlgText(pnl, intro, fs, C_TEXT, tx, ty, tw) + 4dip
	If Landscape = False Then
		gx = 6dip
		gy = ty
		gw = w - 12dip
		gh = Min(180dip, Max(120dip, maxH * 0.3))
		ty = gy + gh + 6dip
	End If
	For rIdx = 0 To rows.Size - 1
		Dim r() As Object = rows.Get(rIdx)
		ty = AddDlgText(pnl, r(1), fs, Genres.Color(r(0)), tx, ty, tw)
	Next
	ty = AddDlgText(pnl, hint, fs - 1, C_MUTED, tx, ty + 4dip, tw) + 6dip
	If Landscape Then
		gh = Max(ty, Min(maxH, 260dip)) - 12dip
		ty = Max(ty, gh + 12dip)
	End If
	pnl.Height = Min(ty, maxH)
	Dim gv As GraphView
	gv.Initialize(Me, "GenreGraph")
	gv.YMin = -6
	gv.YMax = 9
	gv.YStep = 3
	gv.AddTo(pnl, gx, gy, gw, gh)
	For rIdx = 0 To rows.Size - 1
		Dim r2() As Object = rows.Get(rIdx)
		gv.AddCurve(EqMath.EqCurve(Genres.Filters(r2(0))), Genres.Color(r2(0)), 2.5dip, False)
	Next
	gv.Draw
	Dialog.Title = "Create genre presets"
	Wait For (Dialog.ShowCustom(pnl, "Create", "", "Cancel")) Complete (Result As Int)
	Dialog.Title = ""
	If Result = xui.DialogResponse_Positive Then GenreRun(plan)
End Sub

'Adds a wrapped label to a dialog panel; returns the y below it.
Private Sub AddDlgText(Parent As B4XView, Text As String, Size As Float, Color As Int, X As Int, Y As Int, W As Int) As Int
	Dim h As Int = TextHeight(Text, W, Size)
	Dim l As B4XView = MkLabel(Text, Size, Color, False)
	l.SetTextAlignment("TOP", "LEFT")
	Parent.AddView(l, X, Y, W, h)
	Return Y + h + 2dip
End Sub

'Backs up the target memories, creates the presets, and reports.
Private Sub GenreRun(Plan As List) As ResumableSub
	If Link.Ready = False Or Applying Then Return False
	Applying = True
	StopCountdown
	For pIdx = 0 To Plan.Size - 1
		Dim item() As Object = Plan.Get(pIdx)
		Dim mem As Int = item(0)
		SetBusy("Backing up memory " & mem)
		Wait For (Dev.ReadMemory(mem + 1)) Complete (MemState As DspState)
		If Dev.LastError <> "" Then
			Applying = False
			SetBusy("")
			ShowError("Genre presets not created", "Couldn't back up memory " & mem & " first: " & Dev.LastError)
			Return False
		End If
		AppFiles.WriteState(AppFiles.BACKUPS, "memory" & mem & "-before-genre", MemState)
	Next
	SetBusy("Creating genre presets")
	Wait For (Dev.CreateGenrePresets(Plan)) Complete (R As OpResult)
	Applying = False
	SetBusy("")
	If Dev.HasState Then
		If HasDraft Then
			Draft.PresetNames = Dev.State.PresetNames
			Draft.PresetCurrent = Dev.State.PresetCurrent
		End If
	Else
		Wait For (ReadAllFlow(False)) Complete (Done As Boolean)
	End If
	If R.Ok Then
		Dim made As StringBuilder
		made.Initialize
		For pIdx = 0 To Plan.Size - 1
			Dim it() As Object = Plan.Get(pIdx)
			If made.Length > 0 Then made.Append(", ")
			made.Append(it(1)).Append(" (memory ").Append(it(0)).Append(")")
		Next
		Toast("Created and verified " & made.ToString & ". Your live settings are back as they were.", "info")
	Else
		ShowError("Genre presets", R.Msg & Chr(10) & Chr(10) & "The memories' old contents were backed up first (Files tab).")
	End If
	ShowTab(CurrentTab)
	RefreshHeader
	Return R.Ok
End Sub

' --- Memory, Align, Files ---------------------------------------------------------------------------

Private Sub BuildMemory
	CardBegin("Memories (presets)")
	If Dev.HasState = False Then
		AddHint("Connect to the DSP to see, load and save its memories.")
		CardEnd
		Return
	End If
	AddHint("Each memory stores gains, delays, crossovers, EQs and limiters. The mixer, master volume, noise gate and source level are shared by all memories. Saving backs up the memory's old contents first (Files tab).")
	Dim st As DspState = Dev.State
	For slot = 2 To 7
		Dim c As List = Cols(Array As Float(2.6, 1, 1))
		Dim nm As String = st.PresetNames.GetDefault(slot, "")
		Dim t As String = "Memory " & (slot - 1)
		If nm <> "" And nm <> "" & (slot - 1) Then t = t & ": " & nm
		If st.PresetCurrent = slot Then t = t & "  (current)"
		Dim l As B4XView = MkLabel(t, 14, IIf(st.PresetCurrent = slot, C_OK, C_TEXT), st.PresetCurrent = slot)
		Put(l, c, 0, 40dip)
		Put(MkButton("Load", "mem.load|" & slot, C_FIELD, C_TEXT), c, 1, 40dip)
		Put(MkButton("Save", "mem.save|" & slot, C_FIELD, C_TEXT), c, 2, 40dip)
		PY = PY + 44dip
	Next
	Dim c2 As List = Cols(Array As Float(1))
	Put(MkButton("Back up all 6 memories", "mem.backupall", C_FIELD, C_TEXT), c2, 0, 40dip)
	PY = PY + 44dip
	CardEnd
	CardBegin("Genre presets")
	AddHint("Makes Rock, Rap, Pop and Acoustic versions of memory 1 in memories 2 to 5: the same tuning plus a gentle tone curve on the input EQ, with the gains lowered so nothing gets louder.")
	Dim c3 As List = Cols(Array As Float(1))
	Put(MkButton("Create genre presets from memory 1...", "mem.genre", C_FIELD, C_TEXT), c3, 0, 40dip)
	PY = PY + 44dip
	CardEnd
End Sub

Private Sub DistUnit As String
	Return Settings("dist_unit")
End Sub

Private Sub Settings(Key As String) As Object
	Return AppFiles.Settings.Get(Key)
End Sub

Private Sub UnitFactor As Double
	Select DistUnit
		Case "in"
			Return 0.0254
		Case "m"
			Return 1
	End Select
	Return 0.01
End Sub

Private Sub Distances As List
	Return AppFiles.Settings.Get("distances")
End Sub

Private Sub BuildAlign
	CardBegin("Time alignment")
	AddHint("Measure from each speaker to the driver's head. The farthest speaker gets 0 ms; nearer ones are delayed so every speaker's sound arrives together (343 m/s). Leave a channel blank to skip it.")
	Dim c0 As List = Cols(Array As Float(1))
	Put(MkButton("Unit: " & DistUnit & " (tap to change)", "unit", C_FIELD, C_TEXT), c0, 0, 36dip)
	PY = PY + 42dip
	Dim hw() As Float = Array As Float(2.2, 1.3, 1.1, 1.1)
	Dim hdr As List = Cols(hw)
	Put(RowLabel("Channel"), hdr, 0, 20dip)
	Put(RowLabel("Distance"), hdr, 1, 20dip)
	Put(RowLabel("Calc. ms"), hdr, 2, 20dip)
	Put(RowLabel("Draft ms"), hdr, 3, 20dip)
	PY = PY + 22dip
	Dim calc As List = Model.AlignDelays(Distances)
	For ch = 0 To NumOutputs - 1
		Dim c As List = Cols(hw)
		Put(MkLabel(ChannelTitle(ch), 13, C_TEXT, False), c, 0, 38dip)
		Dim d As Double = Distances.Get(ch)
		Dim dt As String = "-"
		If d >= 0 Then dt = NumberFormat2(d / UnitFactor, 1, 1, 0, False)
		Put(MkButton(dt, "dist|" & ch, C_FIELD, C_TEXT), c, 1, 38dip)
		Dim cv As Double = calc.Get(ch)
		Put(MkLabel(IIf(cv < 0, "-", NumberFormat2(cv, 1, 2, 2, False)), 13, C_ACCENT, False), c, 2, 38dip)
		If HasDraft Then
			Dim o As DspOutput = Draft.Outputs.Get(ch)
			Put(MkLabel(NumberFormat2(o.DelayMs, 1, 2, 2, False), 13, C_MUTED, False), c, 3, 38dip)
		End If
		PY = PY + 42dip
	Next
	Dim c2 As List = Cols(Array As Float(1, 1))
	Put(MkButton("Use calculated delays", "align.use", C_ACCENT, xui.Color_White), c2, 0, 40dip)
	Put(MkButton("All delays to 0", "align.zero", C_FIELD, C_TEXT), c2, 1, 40dip)
	PY = PY + 44dip
	AddHint("The delays go into the draft; press Apply to send them. Tip: after aligning, try the sub's Phase 180 and keep whichever gives more bass at the driver's seat.")
	CardEnd
End Sub

Private Sub BuildFiles
	CardBegin("Settings files")
	AddHint("Files use the PC tool's sixten-settings/1 JSON format, so they move between phone and PC. A backup is saved automatically every time the app connects.")
	Dim c As List = Cols(Array As Float(1, 1))
	Put(MkButton("Export DSP settings", "file.exportdev", C_FIELD, C_TEXT), c, 0, 40dip)
	Put(MkButton("Export draft", "file.exportdraft", C_FIELD, C_TEXT), c, 1, 40dip)
	PY = PY + 44dip
	Dim c1 As List = Cols(Array As Float(1, 1))
	Put(MkButton("Import a file...", "file.import", C_ACCENT, xui.Color_White), c1, 0, 40dip)
	Put(MkButton("New from factory defaults...", "file.new", C_FIELD, C_TEXT), c1, 1, 40dip)
	PY = PY + 44dip
	CardEnd
	CardBegin("Saved on this phone")
	Dim files As List = AppFiles.ListFiles
	If files.Size = 0 Then AddHint("Nothing yet.")
	Dim shown As Int = 0
	For Each f As Map In files
		shown = shown + 1
		If shown > 40 Then
			AddHint("(older files not shown)")
			Exit
		End If
		Dim folder As String = f.Get("folder")
		Dim name As String = f.Get("name")
		AddText(name, 13, C_TEXT, False)
		Dim r As List = Cols(Array As Float(1.4, 1, 1))
		Dim key As String = folder & "|" & name
		Put(MkButton("Use as draft", "file.use|" & key, C_FIELD, C_TEXT), r, 0, 36dip)
		Put(MkButton("Share", "file.share|" & key, C_FIELD, C_TEXT), r, 1, 36dip)
		Put(MkButton("Delete", "file.del|" & key, C_FIELD, C_DANGER), r, 2, 36dip)
		PY = PY + 44dip
	Next
	CardEnd
End Sub

' --- More ------------------------------------------------------------------------------------------

Private Sub BuildMore
	CardBegin("DSP connection")
	Dim id As String = Settings("device_id")
	Dim nm As String = Settings("device_name")
	If id = "" Then
		AddHint("No DSP chosen yet. Tap Scan, then pick the one called " & QUOTE & "Car Music(BLE)" & QUOTE & ".")
	Else
		AddText("DSP: " & IIf(nm = "", "(unnamed)", nm) & "  " & id, 13, C_TEXT, False)
	End If
	Dim c As List = Cols(Array As Float(1, 1, 1))
	Put(MkButton(IIf(Transport.Scanning, "Scanning...", "Scan"), "conn.scan", C_FIELD, C_TEXT), c, 0, 40dip)
	Put(MkButton("Connect", "conn.connect", C_ACCENT, xui.Color_White), c, 1, 40dip)
	Put(MkButton("Disconnect", "conn.disconnect", C_FIELD, C_TEXT), c, 2, 40dip)
	PY = PY + 44dip
	Dim c1 As List = Cols(Array As Float(1, 1))
	Put(MkButton("Re-read all", "conn.reread", C_FIELD, C_TEXT), c1, 0, 40dip)
	Dim ac As Boolean = AppFiles.GetBool("auto_connect")
	Put(MkButton(IIf(ac, "Auto-connect: on", "Auto-connect: off"), "autoconnect", C_FIELD, IIf(ac, C_OK, C_MUTED)), c1, 1, 40dip)
	PY = PY + 44dip
	For Each d As Map In SortedScan
		Dim r As List = Cols(Array As Float(3, 1))
		Dim dn As String = d.Get("name")
		If dn = "" Then dn = "(no name)"
		Dim txt As String = dn & "  " & NumberFormat(d.Get("rssi"), 1, 0) & " dBm" & Chr(10) & d.Get("id")
		Dim likely As Boolean = d.Get("likely")
		Put(MkLabel(txt, 12, IIf(likely, C_OK, C_TEXT), likely), r, 0, 40dip)
		Put(MkButton("Use", "conn.use|" & d.Get("id"), C_FIELD, C_TEXT), r, 1, 40dip)
		PY = PY + 44dip
	Next
	CardEnd

	CardBegin("Applying")
	Dim c3 As List = Cols(Array As Float(1))
	Dim ms As Int = Settings("auto_delay_ms")
	Put(MkButton("Auto-apply countdown: " & NumberFormat2(ms / 1000, 1, 1, 1, False) & " s", "delay.cycle", C_FIELD, C_TEXT), c3, 0, 40dip)
	PY = PY + 44dip
	AddHint("Auto-apply sends edits after this countdown. A gain increase over 6 dB or an unmute always waits for you to press Apply. MUTE ALL is sent at once, ahead of anything queued. Channel and input names are on the Settings tab.")
	CardEnd

	CardBegin("Diagnostics")
	Dim c4 As List = Cols(Array As Float(1, 1, 1))
	Put(MkButton("Run self tests", "selftest", C_FIELD, C_TEXT), c4, 0, 40dip)
	Put(MkButton("Share log", "log.share", C_FIELD, C_TEXT), c4, 1, 40dip)
	Put(MkButton(IIf(AppLog.Verbose, "Verbose: on", "Verbose: off"), "log.verbose", C_FIELD, IIf(AppLog.Verbose, C_WARN, C_MUTED)), c4, 2, 40dip)
	PY = PY + 44dip
	If TestLines.Size > 0 Then
		Dim sbt As StringBuilder
		sbt.Initialize
		For Each l As String In TestLines
			If l.StartsWith("PASS") = False Then sbt.Append(l).Append(Chr(10))
		Next
		If sbt.Length = 0 Then sbt.Append("all passed")
		AddText("Self tests: " & TestLines.Get(TestLines.Size - 1) & Chr(10) & sbt.ToString.Trim, 12, _
			IIf(sbt.ToString.Contains("FAIL"), C_DANGER, C_OK), False)
	End If
	AddText("Link stats: " & StatsText, 12, C_MUTED, False)
	Dim sbl As StringBuilder
	sbl.Initialize
	For Each l As String In AppLog.LastLines(25)
		sbl.Append(l).Append(Chr(10))
	Next
	AddText(sbl.ToString, 10, C_MUTED, False)
	CardEnd

	CardBegin("About")
	AddText("SixTen DSP Control " & APP_VERSION, 15, C_TEXT, True)
	AddText("Supports the B2 Audio SixTen and Six Twelve car DSPs over Bluetooth LE: gains, delays, crossovers, EQ, mixer, limiters, memories and settings files.", 13, C_TEXT, False)
	AddText("Distributed with the permission of B2 Audio; not an official B2 Audio product, and not supported by B2 Audio.", 13, C_TEXT, False)
	AddText("Use at your own risk: provided as is, without warranty of any kind. Wrong settings can damage speakers, amplifiers or hearing; start at low volume.", 13, C_WARN, False)
	CardEnd
End Sub

Private Sub StatsText As String
	Dim sb As StringBuilder
	sb.Initialize
	For Each k As String In Link.Stats.Keys
		If sb.Length > 0 Then sb.Append(", ")
		sb.Append(k.Replace("_", " ")).Append(" ").Append(Link.Stats.Get(k))
	Next
	Return sb.ToString
End Sub

Private Sub SortedScan As List
	Dim out As List
	out.Initialize
	For pass = 0 To 2
		For Each d As Map In ScanResults
			Dim likely As Boolean = d.Get("likely")
			Dim dname As String = d.Get("name")
			Dim named As Boolean = dname <> ""
			Dim p As Int = 2
			If likely Then
				p = 0
			Else If named Then
				p = 1
			End If
			If p = pass Then out.Add(d)
		Next
	Next
	Return out
End Sub

' --- refreshing ---------------------------------------------------------------------------------

Private Sub RefreshValues
	RefreshPrefix("")
End Sub

'Updates the bound views whose path starts with Prefix ("" = all).
Private Sub RefreshPrefix(Prefix As String)
	If HasDraft = False Then Return
	Dim hasDev As Boolean = Dev.HasState And Model.SameShape(Dev.State, Draft) = ""
	For Each bv As BoundView In Bound
		If Prefix <> "" And bv.Path.StartsWith(Prefix) = False Then Continue
		Dim v As Object = Edits.GetValue(Draft, bv.Path)
		If v = Null Then Continue
		Dim dirty As Boolean = hasDev And Edits.IsDirty(Dev.State, Draft, bv.Path)
		Dim border As Int = 0
		If dirty Then border = C_WARN
		Select bv.Kind
			Case "gain"
				bv.View.Text = FmtGain(v)
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "eqgain"
				Dim g As Double = v
				bv.View.Text = IIf(g > 0, "+", "") & NumberFormat2(g, 1, 1, 1, False)
				StyleButton(bv.View, C_FIELD, IIf(g = 0, C_MUTED, C_TEXT), border)
			Case "delay"
				bv.View.Text = NumberFormat2(v, 1, 2, 2, False) & " ms"
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "freq"
				bv.View.Text = v & " Hz"
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "freqc"
				bv.View.Text = v
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "q"
				bv.View.Text = NumberFormat2(v, 1, 2, 2, False)
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "type"
				bv.View.Text = Model.FilterTypeName(v)
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "mix"
				Dim mv As Int = v
				bv.View.Text = mv
				StyleButton(bv.View, IIf(mv > 0, 0xFF24456E, C_FIELD), IIf(mv > 0, xui.Color_White, C_MUTED), border)
			Case "thr", "ngthr"
				bv.View.Text = v & " dB"
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "atk"
				bv.View.Text = Model.FmtNum(v) & " ms"
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "rel"
				bv.View.Text = v & " ms"
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "num"
				bv.View.Text = Model.FmtNum(v)
				StyleButton(bv.View, C_FIELD, C_TEXT, border)
			Case "mute"
				Dim on As Boolean = v
				bv.View.Text = IIf(on, "MUTED", "Mute")
				StyleButton(bv.View, IIf(on, C_DANGER, C_FIELD), IIf(on, xui.Color_White, C_MUTED), border)
			Case "phase"
				Dim on As Boolean = v
				bv.View.Text = IIf(on, "Phase 180", "Phase 0")
				StyleButton(bv.View, IIf(on, C_ACCENT, C_FIELD), IIf(on, xui.Color_White, C_MUTED), border)
			Case "eqon"
				Dim on As Boolean = v
				bv.View.Text = IIf(on, "On", "Off")
				StyleButton(bv.View, IIf(on, C_FIELD, 0xFF3A2A2A), IIf(on, C_OK, C_DANGER), border)
			Case "on"
				Dim on As Boolean = v
				bv.View.Text = IIf(on, "On", "Off")
				StyleButton(bv.View, IIf(on, C_OK, C_FIELD), IIf(on, xui.Color_White, C_MUTED), border)
		End Select
	Next
End Sub

Private Sub FmtGain(V As Double) As String
	Dim s As String = NumberFormat2(Abs(V), 1, 1, 1, False)
	If V < 0 Then Return "-" & s & " dB"
	Return "+" & s & " dB"
End Sub

Private Sub CurrentChanges As List
	If HasDraft And Dev.HasState Then Return Edits.Changes(Dev.State, Draft)
	Dim l As List
	l.Initialize
	Return l
End Sub

Private Sub GuardedOf(Changes As List) As List
	Dim g As List
	g.Initialize
	For Each it As ChangeItem In Changes
		If it.Guard <> "" Then g.Add(it)
	Next
	Return g
End Sub

Private Sub RefreshHeader
	If Built = False Then Return
	Dim st As String = Link.State
	Dim dot As Int = C_DANGER
	Dim t As String
	Select st
		Case "ready"
			dot = C_OK
			t = "Connected"
			If Dev.Profile.IsInitialized Then t = t & ": " & Dev.Profile.Name
			If Link.HasInfo Then t = t & IIf(Landscape, "  ", Chr(10)) & "fw " & Link.Info.Firmware
			If Dev.HasState And Dev.State.Voltage > 0 Then t = t & "  " & NumberFormat2(Dev.State.Voltage, 1, 2, 2, False) & " V"
		Case "connecting", "reconnecting"
			dot = C_WARN
			t = IIf(st = "connecting", "Connecting", "Reconnecting")
			If Link.StateDetail <> "" Then t = t & " (" & Link.StateDetail & ")"
		Case "handshake"
			dot = C_WARN
			t = "Talking to DSP"
		Case "disconnected"
			t = "Disconnected"
			If Link.StateDetail <> "" Then t = t & ": " & Link.StateDetail
		Case Else
			t = "Not connected"
			If Link.StateDetail <> "" Then t = t & ": " & Link.StateDetail
	End Select
	If Transport.PoweredOn = False And st <> "ready" Then t = "Bluetooth is off"
	lblStatus.Text = t
	lblDot.SetColorAndBorder(dot, 0, 0, 6dip)
	Dim ch As List = CurrentChanges
	Dim n As Int = ch.Size
	btnApply.Text = IIf(n > 0, "Apply (" & n & ")", "Apply")
	btnApply.Enabled = n > 0 And Applying = False
	StyleButton(btnApply, IIf(n > 0, C_ACCENT, C_FIELD), IIf(n > 0, xui.Color_White, C_MUTED), 0)
	btnChanges.Enabled = n > 0
	btnChanges.TextColor = IIf(n > 0, C_TEXT, C_MUTED)
	btnDiscard.Enabled = n > 0 And Applying = False
	btnDiscard.TextColor = IIf(n > 0, C_TEXT, C_MUTED)
	Dim auto As Boolean = AppFiles.GetBool("auto_apply")
	btnAuto.Text = IIf(auto, "Auto: on", "Auto: off")
	btnAuto.TextColor = IIf(auto, C_OK, C_MUTED)
	Dim muted As Boolean = Dev.HasState And Dev.State.Master.Mute
	btnMute.Text = IIf(muted, "MUTED - unmute", "MUTE ALL")
	StyleButton(btnMute, IIf(muted, C_WARN, C_DANGER), xui.Color_White, 0)
	RefreshNote(ch)
	UpdateBusy
End Sub

Private Sub RefreshNote(Ch As List)
	Dim note As String = ""
	Dim guarded As List = GuardedOf(Ch)
	Dim mismatch As String = DraftMismatch
	If mismatch <> "" Then
		note = "Can't apply: " & mismatch
	Else If Deadline > 0 Then
		note = "Applying in " & NumberFormat2(Max(0, Deadline - DateTime.Now) / 1000, 1, 1, 1, False) & " s  (tap to cancel)"
	Else If AppFiles.GetBool("auto_apply") And guarded.Size > 0 Then
		Dim sb As StringBuilder
		sb.Initialize
		For Each it As ChangeItem In guarded
			If sb.Length > 0 Then sb.Append(", ")
			Dim words() As String = Regex.Split(" ", it.Desc)
			sb.Append(words(0)).Append(" ").Append(it.Guard)
		Next
		note = "Needs Apply: " & sb.ToString
	Else If Ch.Size > 0 And Link.Ready = False Then
		note = Ch.Size & " edit(s) kept as draft; connect and press Apply"
	End If
	btnNote.Text = note
End Sub

Private Sub UpdateBusy
	If Built = False Then Return
	Dim t As String = BusyText
	If t <> "" And ProgText <> "" Then
		If ProgTotal > 0 Then t = t & " " & ProgDone & "/" & ProgTotal
		t = t & ": " & ProgText
	End If
	lblBusy.Text = t
	Dim frac As Float = 0
	If BusyText <> "" And ProgTotal > 0 Then frac = Min(1, ProgDone / ProgTotal)
	If BusyText <> "" And ProgTotal = 0 Then frac = 1
	pbFill.Width = pbBack.Width * frac
	pbFill.Color = IIf(ProgTotal = 0 And BusyText <> "", C_WARN, C_ACCENT)
End Sub

Private Sub SetBusy(Text As String)
	BusyText = Text
	ProgDone = 0
	ProgTotal = 0
	ProgText = ""
	RefreshHeader
End Sub

Private Sub Toast(Text As String, Level As String)
	If Built = False Then
		AppLog.Info("toast: " & Text)
		Return
	End If
	ToastSession = ToastSession + 1
	Dim my As Int = ToastSession
	Dim w As Int = Root.Width - 52dip
	Dim h As Int = Min(TextHeight(Text, w, 14) + 8dip, Root.Height / 2)
	lblToast.Text = Text
	lblToast.TextColor = IIf(Level = "warn", C_WARN, IIf(Level = "error", C_DANGER, C_TEXT))
	pnlToast.SetLayoutAnimated(0, 16dip, Root.Height - h - 40dip, Root.Width - 32dip, h)
	lblToast.SetLayoutAnimated(0, 10dip, 0, w, h)
	pnlToast.Visible = True
	pnlToast.BringToFront
	AppLog.Info("toast: " & Text)
	Sleep(IIf(Level = "info", 3500, 6000))
	If my = ToastSession Then pnlToast.Visible = False
End Sub

Private Sub ShowError(Title As String, Text As String)
	AppLog.Error(Title & ": " & Text)
	xui.MsgboxAsync(Text, Title)
End Sub

Private Sub Confirm(Title As String, Text As String, Yes As String) As ResumableSub
	Dim sf As Object = xui.Msgbox2Async(Text, Title, Yes, "", "Cancel", Null)
	Wait For (sf) Msgbox_Result (Result As Int)
	Return Result = xui.DialogResponse_Positive
End Sub

' --- actions -------------------------------------------------------------------------------------

Private Sub btn_Click
	Dim b As B4XView = Sender
	Dim tag As String = b.Tag
	HandleAction(tag)
End Sub

Private Sub HandleAction(Tag As String)
	Dim parts() As String = Regex.Split("\|", Tag)
	Dim a As String = parts(0)
	Select a
		Case "tab"
			ShowTab(parts(1))
		Case "step"
			If HasDraft = False Then Return
			Dim v As Double = Edits.GetValue(Draft, parts(1))
			SetEdit(parts(1), v + parts(2))
		Case "set"
			If HasDraft = False Then Return
			Dim sv2 As Double = parts(2)
			SetEdit(parts(1), sv2)
		Case "fstep"
			If HasDraft = False Then Return
			Dim f As Int = Edits.GetValue(Draft, parts(1))
			SetEdit(parts(1), Edits.StepFreq(f, parts(2)))
		Case "qstep"
			If HasDraft = False Then Return
			Dim q As Double = Edits.GetValue(Draft, parts(1))
			SetEdit(parts(1), Edits.StepQ(q, parts(2)))
		Case "tog"
			If HasDraft = False Then Return
			Dim on As Boolean = Edits.GetValue(Draft, parts(1))
			SetEdit(parts(1), Not(on))
		Case "num"
			EditNumber(parts(1))
		Case "type"
			EditType(parts(1))
		Case "band"
			SelBand = parts(1)
			ShowTab("eq")
		Case "eqch"
			Dim nx As Int = EqCh + parts(1)
			If nx < -1 Then nx = NumOutputs - 1
			If nx >= NumOutputs Then nx = -1
			SetEqChannel(nx)
		Case "eqpick"
			PickEqChannel
		Case "eq.flat", "eq.undo", "eq.copy", "eq.rewuse", "eq.rewdismiss"
			EqTool(a)
		Case "eq.rew"
			ImportRew
		Case "apply"
			DoApply(True)
		Case "changes"
			ShowChanges
		Case "undo"
			UndoAll
		Case "auto"
			AppFiles.Settings.Put("auto_apply", Not(AppFiles.GetBool("auto_apply")))
			AppFiles.SaveSettings
			If AppFiles.GetBool("auto_apply") Then StartCountdown Else StopCountdown
			RefreshHeader
		Case "cancelcd"
			StopCountdown
		Case "mute"
			MuteAll
		Case "linked"
			AppFiles.Settings.Put("linked", Not(AppFiles.GetBool("linked")))
			AppFiles.SaveSettings
			ShowTab(CurrentTab)
		Case "mem.load"
			MemoryLoad(parts(1))
		Case "mem.save"
			MemorySave(parts(1))
		Case "mem.backupall"
			BackupAllMemories
		Case "mem.genre"
			GenreDialog
		Case "orient"
			#If B4A
			Dim o As String = AppFiles.Settings.GetDefault("orientation", "auto")
			If o = "auto" Then
				o = "landscape"
			Else If o = "landscape" Then
				o = "portrait"
			Else
				o = "auto"
			End If
			AppFiles.Settings.Put("orientation", o)
			AppFiles.SaveSettings
			ApplyOrientation
			ShowTab(CurrentTab)
			#End If
		Case "unit"
			Dim u As String = DistUnit
			If u = "cm" Then
				u = "in"
			Else If u = "in" Then
				u = "m"
			Else
				u = "cm"
			End If
			AppFiles.Settings.Put("dist_unit", u)
			AppFiles.SaveSettings
			ShowTab(CurrentTab)
		Case "dist"
			EditDistance(parts(1))
		Case "align.use"
			UseCalculatedDelays
		Case "align.zero"
			If HasDraft = False Then Return
			For ch = 0 To Draft.Outputs.Size - 1
				Edits.SetValue(Draft, "o" & ch & ".delay", 0, False)
			Next
			DraftChanged
			ShowTab(CurrentTab)
		Case "file.exportdev"
			If Dev.HasState = False Then
				Toast("Not connected: there are no DSP settings to export yet.", "warn")
				Return
			End If
			ExportState(Dev.State, "dsp")
		Case "file.exportdraft"
			If HasDraft = False Then Return
			ExportState(Draft, "draft")
		Case "file.import"
			ImportFile
		Case "file.new"
			NewFromDefaults
		Case "file.use"
			UseFile(parts(1), parts(2))
		Case "file.share"
			ShareFile(AppFiles.Dir(parts(1)), parts(2), "application/json")
		Case "file.del"
			DeleteFile(parts(1), parts(2))
		Case "conn.scan"
			Scan
		Case "conn.connect"
			Dim id As String = Settings("device_id")
			If id = "" Then
				Toast("Choose your DSP first: tap Scan and pick " & QUOTE & "Car Music(BLE)" & QUOTE & ".", "warn")
				ShowTab("more")
				Scan
			Else
				ConnectFlow(id)
			End If
		Case "conn.disconnect"
			UserClosed = True
			Link.Close
			RefreshHeader
		Case "conn.reread"
			Reread
		Case "conn.use"
			UseDevice(parts(1))
		Case "autoconnect"
			AppFiles.Settings.Put("auto_connect", Not(AppFiles.GetBool("auto_connect")))
			AppFiles.SaveSettings
			ShowTab(CurrentTab)
		Case "name"
			EditName(AppFiles.ChannelNames, parts(1), "CH" & (parts(1) + 1))
		Case "iname"
			Dim raw() As String = Array As String("IN1", "IN2", "IN3", "IN4", "IN5", "IN6", "BT L", "BT R")
			EditName(AppFiles.InputNames, parts(1), raw(parts(1)))
		Case "delay.cycle"
			Dim ms As Int = Settings("auto_delay_ms")
			Dim opts() As Int = Array As Int(1500, 2500, 3500, 5000)
			Dim nxt As Int = opts(0)
			For i = 0 To opts.Length - 1
				If opts(i) = ms Then nxt = opts((i + 1) Mod opts.Length)
			Next
			AppFiles.Settings.Put("auto_delay_ms", nxt)
			AppFiles.SaveSettings
			ShowTab(CurrentTab)
		Case "selftest"
			RunSelfTests
		Case "pw.show"
			PasswordShow
		Case "pw.change"
			PasswordChange(False)
		Case "pw.reset"
			PasswordChange(True)
		Case "log.share"
			File.WriteString(AppFiles.BaseDir, "sixten-log.txt", AppLog.AllText & Chr(10) & "Link stats: " & StatsText)
			ShareFile(AppFiles.BaseDir, "sixten-log.txt", "text/plain")
		Case "log.verbose"
			AppLog.Verbose = Not(AppLog.Verbose)
			AppFiles.Settings.Put("verbose_log", AppLog.Verbose)
			AppFiles.SaveSettings
			ShowTab(CurrentTab)
	End Select
End Sub

' --- draft editing -------------------------------------------------------------------------------

Private Sub SetEdit(Path As String, Value As Object)
	Edits.SetValue(Draft, Path, Value, AppFiles.GetBool("linked"))
	DraftChanged
End Sub

Private Sub DraftChanged
	RefreshValues
	RefreshHeader
	If CurrentTab = "eq" Then DrawEqGraph
	If CurrentTab = "xover" Then DrawXoGraph
	If AppFiles.GetBool("auto_apply") Then StartCountdown
End Sub

Private Sub PathTitle(Path As String) As String
	Dim k As String = Edits.KindOf(Path)
	Dim what As String
	If Path.StartsWith("m.") Then
		what = "Master volume"
	Else If Path.StartsWith("ng.") Then
		what = "Noise gate"
	Else If Path = "src" Then
		what = "Source attenuation"
	Else If Path.StartsWith("ein.") Then
		what = "Input EQ band " & (Edits.FieldOf(Path).SubString2(0, Edits.FieldOf(Path).IndexOf(".")).As(Int) + 1)
	Else If Path.StartsWith("x") Then
		Dim inp As Int = Edits.FieldOf(Path)
		what = ChannelTitle(Edits.ChannelOf(Path)) & " from " & AppFiles.InputNames.Get(inp)
	Else If Path.StartsWith("e") Then
		Dim bandNo As Int = Edits.FieldOf(Path).SubString2(0, Edits.FieldOf(Path).IndexOf("."))
		what = ChannelTitle(Edits.ChannelOf(Path)) & " EQ band " & (bandNo + 1)
	Else
		what = ChannelTitle(Edits.ChannelOf(Path))
	End If
	Dim unit As String
	Select k
		Case "gain"
			unit = "gain (dB, -60 to +6)"
		Case "delay"
			unit = "delay (ms, 0 to 20)"
		Case "freq"
			unit = "frequency (Hz, 20 to 20000)"
		Case "eqgain"
			unit = "gain (dB, -15 to +15)"
		Case "q"
			unit = "Q (0.3 to 15)"
		Case "mix"
			unit = "level (0 to 100)"
		Case "thr"
			unit = "limiter threshold (dB, -60 to +6)"
		Case "atk"
			unit = "limiter attack (ms, 0 to 200)"
		Case "rel"
			unit = "limiter release (ms, 0 to 990)"
		Case "ngthr"
			unit = "threshold (dB, -120 to -60)"
		Case "src"
			unit = "(0 to 100)"
		Case Else
			unit = ""
	End Select
	Return what & ": " & unit
End Sub

Private Sub EditNumber(Path As String)
	If HasDraft = False Then Return
	Dim k As String = Edits.KindOf(Path)
	Dim it As B4XInputTemplate
	it.Initialize
	it.lblTitle.Text = PathTitle(Path)
	Dim decimals As Boolean = k = "gain" Or k = "delay" Or k = "eqgain" Or k = "q" Or k = "atk"
	Dim allowNeg As Boolean = k = "gain" Or k = "eqgain" Or k = "thr" Or k = "ngthr"
	it.ConfigureForNumbers(decimals, allowNeg)
	Dim v As Object = Edits.GetValue(Draft, Path)
	it.Text = Model.FmtNum(v)
	Wait For (Dialog.ShowTemplate(it, "OK", "", "Cancel")) Complete (Result As Int)
	If Result <> xui.DialogResponse_Positive Then Return
	If IsNumber(it.Text) = False Then Return
	Dim d As Double = it.Text
	SetEdit(Path, d)
End Sub

Private Sub EditType(Path As String)
	If HasDraft = False Then Return
	Dim desc() As String = Array As String("Butterworth 6 dB/oct", "Butterworth 12", "Butterworth 18", "Butterworth 24", "Butterworth 36", "Butterworth 48", _
		"Bessel 12", "Bessel 24", "Bessel 36", "Bessel 48", "Linkwitz-Riley 12", "Linkwitz-Riley 24", "Linkwitz-Riley 36", "Linkwitz-Riley 48")
	Dim opts As List
	opts.Initialize
	For i = 0 To Model.FilterTypes.Size - 1
		opts.Add(Model.FilterTypes.Get(i) & "  " & desc(i))
	Next
	Dim lt As B4XListTemplate
	lt.Initialize
	lt.Options = opts
	Dim cur As Int = Edits.GetValue(Draft, Path)
	If cur >= 0 And cur < opts.Size Then lt.SelectedItem = opts.Get(cur)
	Dialog.Title = ChannelTitle(Edits.ChannelOf(Path)) & " " & Edits.FieldOf(Path).SubString2(0, 3).ToUpperCase & " type"
	Wait For (Dialog.ShowTemplate(lt, "", "", "Cancel")) Complete (Result As Int)
	Dialog.Title = ""
	If Result <> xui.DialogResponse_Positive Then Return
	Dim idx As Int = opts.IndexOf(lt.SelectedItem)
	If idx >= 0 Then SetEdit(Path, idx)
End Sub

Private Sub EditName(Names As List, Index As Int, Label As String)
	Dim it As B4XInputTemplate
	it.Initialize
	it.lblTitle.Text = "Name for " & Label
	it.Text = Names.Get(Index)
	Wait For (Dialog.ShowTemplate(it, "OK", "", "Cancel")) Complete (Result As Int)
	If Result <> xui.DialogResponse_Positive Then Return
	Dim n As String = it.Text.Trim
	If n = "" Then n = Label
	Names.Set(Index, n)
	AppFiles.SaveSettings
	ShowTab(CurrentTab)
End Sub

Private Sub EditDistance(Ch As Int)
	Dim it As B4XInputTemplate
	it.Initialize
	it.lblTitle.Text = ChannelTitle(Ch) & ": distance (" & DistUnit & "), empty = skip"
	it.ConfigureForNumbers(True, False)
	Dim d As Double = Distances.Get(Ch)
	If d >= 0 Then it.Text = NumberFormat2(d / UnitFactor, 1, 1, 0, False) Else it.Text = ""
	Wait For (Dialog.ShowTemplate(it, "OK", "", "Cancel")) Complete (Result As Int)
	If Result <> xui.DialogResponse_Positive Then Return
	If it.Text.Trim = "" Then
		Distances.Set(Ch, -1)
	Else If IsNumber(it.Text) Then
		Dim v As Double = it.Text
		Distances.Set(Ch, v * UnitFactor)
	End If
	AppFiles.SaveSettings
	ShowTab(CurrentTab)
End Sub

Private Sub UseCalculatedDelays
	If HasDraft = False Then
		Toast("Connect or import settings first.", "warn")
		Return
	End If
	Dim calc As List = Model.AlignDelays(Distances)
	Dim n As Int = 0
	For ch = 0 To Min(calc.Size, Draft.Outputs.Size) - 1
		Dim v As Double = calc.Get(ch)
		If v >= 0 Then
			If v > 20 Then
				ShowError("Delay too long", $"CH${ch + 1} would need ${Model.FmtNum(v)} ms; the DSP allows 20 ms. Check the distances."$)
				Return
			End If
			Edits.SetValue(Draft, "o" & ch & ".delay", v, False)
			n = n + 1
		End If
	Next
	If n = 0 Then
		Toast("Enter some distances first.", "warn")
		Return
	End If
	DraftChanged
	ShowTab(CurrentTab)
	Toast(n & " delay(s) put into the draft. Press Apply to send them.", "info")
End Sub

Private Sub ShowChanges
	Dim ch As List = CurrentChanges
	If ch.Size = 0 Then Return
	Dim sb As StringBuilder
	sb.Initialize
	For Each it As ChangeItem In ch
		sb.Append(Edits.Friendly(it.Desc, AppFiles.ChannelNames))
		If it.Guard <> "" Then sb.Append("  [" & it.Guard & ": needs Apply]")
		sb.Append(Chr(10))
	Next
	xui.MsgboxAsync(sb.ToString, "Unsent changes (" & ch.Size & ")")
End Sub

Private Sub UndoAll
	If Dev.HasState = False Then Return
	Wait For (Confirm("Undo all edits?", "The draft goes back to what the DSP has now. " & CurrentChanges.Size & " unsent change(s) will be thrown away.", "Undo all")) Complete (Ok As Boolean)
	If Ok = False Then Return
	StopCountdown
	Draft = Model.CopyState(Dev.State)
	DraftSource = "DSP"
	ShowTab(CurrentTab)
	RefreshHeader
End Sub

' --- auto-apply countdown ---------------------------------------------------------------------------

Private Sub StartCountdown
	Dim ch As List = CurrentChanges
	If ch.Size = 0 Or Link.Ready = False Then
		StopCountdown
		Return
	End If
	If GuardedOf(ch).Size > 0 Then
		StopCountdown 'guarded changes always wait for Apply
		Return
	End If
	Dim ms As Int = Settings("auto_delay_ms")
	Deadline = DateTime.Now + ms
	RefreshNote(ch)
End Sub

Private Sub StopCountdown
	Deadline = 0
	If Built Then RefreshNote(CurrentChanges)
End Sub

Private Sub CountdownTimer_Tick
	#If B4A
	CheckHostSize
	#End If
	If Deadline = 0 Then Return
	If Dragging Then
		Deadline = Max(Deadline, DateTime.Now + 600) 'never send in the middle of a drag
		Return
	End If
	If DateTime.Now >= Deadline Then
		Deadline = 0
		DoApply(False)
	Else
		btnNote.Text = "Applying in " & NumberFormat2((Deadline - DateTime.Now) / 1000, 1, 1, 1, False) & " s  (tap to cancel)"
	End If
End Sub

' --- applying ----------------------------------------------------------------------------------------

Private Sub DoApply(Manual As Boolean)
	If Applying Then
		If Manual Then Toast("Still sending the previous changes...", "info")
		Return
	End If
	Dim mismatch As String = DraftMismatch
	If mismatch <> "" Then
		If Manual Then ShowError("Not sent", "Not sent: " & mismatch & ". Open a settings file made for this DSP, or Undo all.")
		Return
	End If
	Dim ch As List = CurrentChanges
	If ch.Size = 0 Then Return
	If Link.Ready = False Then
		If Manual Then Toast("Not connected. Your edits are kept; connect (More tab), then press Apply.", "warn")
		Return
	End If
	Dim guarded As List = GuardedOf(ch)
	If guarded.Size > 0 Then
		If Manual = False Then
			RefreshHeader
			Return
		End If
		Dim sb As StringBuilder
		sb.Initialize
		sb.Append("These changes make something louder in a big step:").Append(Chr(10)).Append(Chr(10))
		For Each it As ChangeItem In guarded
			sb.Append(Edits.Friendly(it.Desc, AppFiles.ChannelNames)).Append(" (").Append(it.Guard).Append(")").Append(Chr(10))
		Next
		sb.Append(Chr(10)).Append("Plus ").Append(ch.Size - guarded.Size).Append(" other change(s). Send all ").Append(ch.Size).Append("?")
		Wait For (Confirm("Check before sending", sb.ToString, "Send them")) Complete (Ok As Boolean)
		If Ok = False Then Return
		ch = CurrentChanges
		If ch.Size = 0 Or Applying Then Return
	End If
	Dim errs As List = Model.Validate(Draft)
	If errs.Size > 0 Then
		ShowError("Not sent", "Out of range: " & Model.JoinList(errs, "; "))
		Return
	End If
	StopCountdown
	Applying = True
	Dev.StopRequested = False
	Dim n As Int = ch.Size
	SetBusy(IIf(Manual, "Applying", "Auto-applying"))
	Wait For (Dev.ApplyTarget(Draft)) Complete (R As OpResult) 'the draft is the whole truth
	Applying = False
	Dev.Pending.Clear 'unsent edits stay visible as draft changes
	SetBusy("")
	If R.Stopped Then
		Toast("Stopped for MUTE ALL; the remaining changes were not sent.", "warn")
	Else If R.Ok = False Then
		ShowError("NOT SAVED", R.Msg & Chr(10) & Chr(10) & "Your edits are kept in the draft. Press Apply to try again.")
	Else
		Toast(n & " change(s) applied and verified.", "info")
	End If
	RefreshValues
	RefreshHeader
	If CurrentTab = "eq" Then DrawEqGraph
	If R.Ok And AppFiles.GetBool("auto_apply") And CurrentChanges.Size > 0 Then StartCountdown
End Sub

'MUTE ALL jumps the queue: stop after the command in flight, then mute. Unmuting is an
'explicit, confirmed action.
Private Sub MuteAll
	If Dev.HasState = False Or Link.State = "closed" Then
		Toast("Not connected.", "warn")
		Return
	End If
	Dim muteOn As Boolean = Not(Dev.State.Master.Mute)
	If muteOn = False Then
		Wait For (Confirm("Unmute?", "Unmute all outputs at the current master volume (" & FmtGain(Dev.State.Master.GainDb) & ")?", "Unmute")) Complete (Ok As Boolean)
		If Ok = False Then Return
	End If
	StopCountdown
	Dev.StopRequested = True
	Do While Applying
		Sleep(20)
	Loop
	Dev.StopRequested = False
	Applying = True
	Dim mm As DspMaster = Model.NewMaster(Dev.State.Master.GainDb, muteOn, Dev.State.Master.Phase)
	Dev.Pending.Clear
	Dev.Queue(Array(Model.SetMaster(mm)))
	SetBusy(IIf(muteOn, "Muting", "Unmuting"))
	Wait For (Dev.Flush(True, 3)) Complete (R As OpResult)
	Applying = False
	Dev.Pending.Clear
	SetBusy("")
	If R.Ok Then
		If HasDraft Then Draft.Master.Mute = muteOn
		Toast(IIf(muteOn, "All outputs muted.", "Unmuted."), "info")
	Else
		ShowError(IIf(muteOn, "MUTE failed", "Unmute failed"), R.Msg)
	End If
	RefreshValues
	RefreshHeader
End Sub

' --- connection --------------------------------------------------------------------------------------

Private Sub Startup
	'wait briefly for the Bluetooth state, then auto-connect to the remembered DSP
	Dim t0 As Long = DateTime.Now
	Do While Transport.PoweredOn = False And DateTime.Now - t0 < 2000
		Sleep(100)
	Loop
	RefreshHeader
	Dim id As String = Settings("device_id")
	If id <> "" And AppFiles.GetBool("auto_connect") Then
		ConnectFlow(id)
	Else If id = "" Then
		ShowTab("more")
		Toast("Welcome! Tap Scan and pick your DSP (it's called Car Music(BLE)).", "info")
	End If
End Sub

Private Sub EnsurePermissions As ResumableSub
	#If B4A
	Dim p As Phone
	Dim perms As List
	If p.SdkVersion >= 31 Then
		perms = Array("android.permission.BLUETOOTH_SCAN", "android.permission.BLUETOOTH_CONNECT")
	Else
		perms = Array(rp.PERMISSION_ACCESS_FINE_LOCATION)
	End If
	For Each perm As String In perms
		rp.CheckAndRequest(perm)
		Wait For B4XPage_PermissionResult (Permission As String, Result As Boolean)
		If Result = False Then Return False
	Next
	If p.SdkVersion < 31 And LocationOn = False Then
		Toast("Android 11 and older need Location switched on to find Bluetooth devices.", "warn")
	End If
	#End If
	Return True
End Sub

#If B4A
Private Sub LocationOn As Boolean
	Try
		Dim ctx As JavaObject
		ctx.InitializeContext
		Dim lm As JavaObject = ctx.RunMethod("getSystemService", Array("location"))
		Dim gps As Boolean = lm.RunMethod("isProviderEnabled", Array("gps"))
		Dim net As Boolean = lm.RunMethod("isProviderEnabled", Array("network"))
		Return gps Or net
	Catch
		Return True
	End Try
End Sub
#End If

Private Sub WaitPowered As ResumableSub
	Dim t0 As Long = DateTime.Now
	Do While Transport.PoweredOn = False And DateTime.Now - t0 < 3000
		Sleep(100)
	Loop
	Return Transport.PoweredOn
End Sub

Private Sub Scan
	Wait For (EnsurePermissions) Complete (Ok As Boolean)
	If Ok = False Then
		ShowError("Permission needed", "Bluetooth permission is needed to find and talk to the DSP.")
		Return
	End If
	Wait For (WaitPowered) Complete (On As Boolean)
	If On = False Then
		Toast("Bluetooth is off. Turn it on and try again.", "warn")
		Return
	End If
	ScanResults.Clear
	Transport.StartScan(8000)
	ShowTab("more")
	Sleep(8200)
	If CurrentTab = "more" Then ShowTab("more")
End Sub

Private Sub Ble_DeviceFound (D As Map)
	Dim id As String = D.Get("id")
	For i = 0 To ScanResults.Size - 1
		Dim e As Map = ScanResults.Get(i)
		Dim eid As String = e.Get("id")
		If eid = id Then
			ScanResults.Set(i, D)
			Return
		End If
	Next
	ScanResults.Add(D)
	If CurrentTab = "more" Then ShowTab("more")
End Sub

Private Sub Ble_BtState (PoweredOn As Boolean)
	RefreshHeader
	If PoweredOn And Link.State <> "ready" And Link.Connecting = False And UserClosed = False And Reconnecting = False Then
		Dim id As String = Settings("device_id")
		If id <> "" And AppFiles.GetBool("auto_connect") And Link.DeviceId <> "" Then ConnectFlow(id)
	End If
End Sub

Private Sub UseDevice(Id As String)
	Transport.StopScan
	Dim nm As String = ""
	For Each d As Map In ScanResults
		Dim did As String = d.Get("id")
		If did = Id Then nm = d.Get("name")
	Next
	Dim oldId As String = Settings("device_id")
	If Id <> oldId Then
		'a different DSP: its settings are unknown, start fresh
		HasDraft = False
		Dev.HasState = False
	End If
	AppFiles.Settings.Put("device_id", Id)
	AppFiles.Settings.Put("device_name", nm)
	AppFiles.SaveSettings
	ShowTab("channels")
	ConnectFlow(Id)
End Sub

Private Sub ConnectFlow(Id As String)
	If Link.Connecting Or Reconnecting Then Return
	UserClosed = False
	Wait For (EnsurePermissions) Complete (Ok As Boolean)
	If Ok = False Then
		ShowError("Permission needed", "Bluetooth permission is needed to talk to the DSP.")
		Return
	End If
	Wait For (WaitPowered) Complete (On As Boolean)
	If On = False Then
		Toast("Bluetooth is off. Turn it on, then tap Connect.", "warn")
		RefreshHeader
		Return
	End If
	SetBusy("Connecting")
	Wait For (Link.Open(Id)) Complete (Opened As Boolean)
	SetBusy("")
	If Opened Then
		Wait For (ReadAllFlow(False)) Complete (Done As Boolean)
	Else If Link.Closed And UserClosed = False Then
		ShowError("Not connected", Link.LastError)
	Else If UserClosed = False Then
		Toast("DSP not reachable (" & Link.LastError & "). Will keep trying in the background.", "warn")
		AutoReconnect
	End If
End Sub

'Reads everything. Keeps the user's draft (unsaved edits survive reconnects) unless
'ResetDraft or the draft can't be compared with the device.
Private Sub ReadAllFlow(ResetDraft As Boolean) As ResumableSub
	SetBusy("Reading settings")
	Wait For (Dev.ReadAll) Complete (R As OpResult)
	SetBusy("")
	If R.Ok = False Then
		ShowError("Could not read the settings", R.Msg)
		RefreshHeader
		Return False
	End If
	Dim misfit As String = ""
	If HasDraft And ResetDraft = False Then misfit = Model.SameShape(Dev.State, Draft)
	If misfit <> "" Then
		ShowError("Draft replaced", "Your draft (" & DraftSource & ") is for a " & Model.ModelName(Draft.Outputs.Size) & ", but this DSP is a " _
			& Model.ModelName(Dev.State.Outputs.Size) & ": " & misfit & ". The draft now shows the DSP's settings; files are still on the Files tab.")
	End If
	If ResetDraft Or HasDraft = False Or misfit <> "" Then
		Draft = Model.CopyState(Dev.State)
		HasDraft = True
		DraftSource = "DSP"
	End If
	Draft.PresetNames = Dev.State.PresetNames
	Draft.PresetCurrent = Dev.State.PresetCurrent
	Draft.PresetStartup = Dev.State.PresetStartup
	Draft.HasInfo = Dev.State.HasInfo
	Draft.Info = Dev.State.Info
	Try
		Dim name As String = AppFiles.WriteState(AppFiles.BACKUPS, "auto", Dev.State)
		Dim n As Int = CurrentChanges.Size
		Toast("Connected. Safety backup saved: " & name & IIf(n > 0, Chr(10) & n & " unsent edit(s) in the draft.", ""), "info")
	Catch
		ShowError("Backup failed", "Connected, but the safety backup could not be written: " & LastException.Message)
	End Try
	If FirstReadDone = False And CurrentTab = "more" Then CurrentTab = "channels"
	FirstReadDone = True
	ShowTab(CurrentTab)
	RefreshHeader
	Return True
End Sub

Private Sub Reread
	If Link.Ready = False Then
		Toast("Not connected.", "warn")
		Return
	End If
	Dim n As Int = CurrentChanges.Size
	Dim reset As Boolean = False
	If n > 0 Then
		Wait For (Confirm("Re-read everything?", "Keep your " & n & " unsent edit(s) in the draft?", "Keep edits")) Complete (Keep As Boolean)
		reset = Not(Keep)
	End If
	Wait For (ReadAllFlow(reset)) Complete (Ok As Boolean)
End Sub

Private Sub Link_StateChanged (State As String, Detail As String)
	RefreshHeader
	If State <> "ready" Then PwShown = False
	If CurrentTab = "settings" And Applying = False Then ShowTab("settings") 'enable/disable the password section
	If State = "disconnected" And UserClosed = False And Link.Closed = False And Reconnecting = False And Link.Busy = False Then
		Toast("DSP connection lost (" & Detail & "). Reconnecting...", "warn")
		AutoReconnect
	End If
	If State = "ready" And CurrentTab <> "more" Then RefreshValues
End Sub

'Reconnects in the background after a drop: a few quick tries, then a slower retry loop.
Private Sub AutoReconnect
	If Reconnecting Then Return
	Reconnecting = True
	Dim waits() As Int = Array As Int(500, 5000, 10000, 20000, 30000, 30000, 60000, 60000)
	Dim ok As Boolean = False
	For Each w As Int In waits
		Sleep(w)
		If UserClosed Or Link.Closed Then Exit
		If Link.Ready Then
			ok = True
			Exit
		End If
		If Link.Busy Then Continue
		Wait For (Link.Reconnect(4)) Complete (R As Boolean)
		If R Then
			ok = True
			Exit
		End If
	Next
	Reconnecting = False
	If ok Then
		Wait For (ReadAllFlow(False)) Complete (Done As Boolean)
	Else If UserClosed = False And Link.Closed = False Then
		Toast("Still can't reach the DSP. Tap Connect on the More tab to try again.", "warn")
	End If
	RefreshHeader
End Sub

Private Sub Link_Voltage (V As Double)
	If Dev.HasState Then Dev.State.Voltage = V
	RefreshHeader
End Sub

Private Sub Dev_Progress (P As Map)
	ProgDone = P.Get("done")
	ProgTotal = P.Get("total")
	ProgText = P.Get("text")
	UpdateBusy
End Sub

' --- memories ----------------------------------------------------------------------------------------

Private Sub MemoryLoad(Slot As Int)
	If Link.Ready = False Or Applying Or Dev.HasState = False Then
		Toast("Not connected, settings not read yet, or busy.", "warn")
		Return
	End If
	Dim nm As String = Dev.State.PresetNames.GetDefault(Slot, "")
	Wait For (Confirm("Load memory " & (Slot - 1) & "?", "Memory " & (Slot - 1) & " (" & nm & ") will replace the live settings on the DSP. Unsent edits in your draft will be thrown away.", "Load")) Complete (Ok As Boolean)
	If Ok = False Then Return
	StopCountdown
	Applying = True
	SetBusy("Loading memory " & (Slot - 1))
	Wait For (Dev.PresetLoad(Slot)) Complete (R As OpResult)
	Applying = False
	If R.Ok = False Then
		SetBusy("")
		ShowError("Memory not loaded", R.Msg)
		Return
	End If
	Wait For (ReadAllFlow(True)) Complete (Done As Boolean)
	If Done Then Toast("Memory " & (Slot - 1) & " loaded.", "info")
End Sub

Private Sub MemorySave(Slot As Int)
	If Link.Ready = False Or Applying Or Dev.HasState = False Then
		Toast("Not connected, settings not read yet, or busy.", "warn")
		Return
	End If
	Dim n As Int = CurrentChanges.Size
	If n > 0 Then
		Toast("Apply your " & n & " unsent change(s) first; a memory stores what the DSP is playing now.", "warn")
		Return
	End If
	Dim old As String = Dev.State.PresetNames.GetDefault(Slot, "")
	Dim it As B4XInputTemplate
	it.Initialize
	it.lblTitle.Text = "Save to memory " & (Slot - 1) & ": name (up to 20 letters)"
	If old <> "" And old <> "" & (Slot - 1) Then it.Text = old Else it.Text = "" & (Slot - 1)
	Wait For (Dialog.ShowTemplate(it, "Save", "", "Cancel")) Complete (Result As Int)
	If Result <> xui.DialogResponse_Positive Then Return
	Dim name As String = Dev.CleanPresetName(it.Text, Slot)
	Wait For (Confirm("Save to memory " & (Slot - 1) & "?", "This overwrites memory " & (Slot - 1) & IIf(old <> "", " (" & old & ")", "") & " with the settings the DSP is playing now, named " & name & ". Its old contents are backed up first.", "Save")) Complete (Ok As Boolean)
	If Ok = False Then Return
	Applying = True
	SetBusy("Backing up memory " & (Slot - 1))
	Wait For (Dev.ReadMemory(Slot)) Complete (Mem As DspState)
	If Dev.LastError <> "" Then
		Applying = False
		SetBusy("")
		ShowError("Memory not saved", "Couldn't back up its old contents first: " & Dev.LastError)
		Return
	End If
	Dim backup As String = AppFiles.WriteState(AppFiles.BACKUPS, "memory" & (Slot - 1) & "-before-save", Mem)
	SetBusy("Saving memory " & (Slot - 1))
	Wait For (Dev.PresetSave(Slot, name)) Complete (R As OpResult)
	Applying = False
	SetBusy("")
	If R.Ok Then
		Toast("Saved to memory " & (Slot - 1) & " as " & R.Msg & " and verified. (Old contents: " & backup & ")", "info")
	Else
		ShowError("Memory " & (Slot - 1), R.Msg & Chr(10) & Chr(10) & "Its old contents were backed up to " & backup)
	End If
	ShowTab(CurrentTab)
End Sub

Private Sub BackupAllMemories
	If Link.Ready = False Or Applying Or Dev.HasState = False Then
		Toast("Not connected, settings not read yet, or busy.", "warn")
		Return
	End If
	Applying = True
	For slot = 2 To 7
		SetBusy("Backing up memory " & (slot - 1))
		Wait For (Dev.ReadMemory(slot)) Complete (Mem As DspState)
		If Dev.LastError <> "" Then
			Applying = False
			SetBusy("")
			ShowError("Memory backup failed", Dev.LastError)
			Return
		End If
		AppFiles.WriteState(AppFiles.BACKUPS, "memory" & (slot - 1) & "-backup", Mem)
	Next
	Applying = False
	SetBusy("")
	Toast("All 6 memories backed up (Files tab).", "info")
	If CurrentTab = "files" Then ShowTab("files")
End Sub

' --- files -------------------------------------------------------------------------------------------

Private Sub ExportState(S As DspState, Tag As String)
	Try
		Dim name As String = AppFiles.WriteState(AppFiles.EXPORTS, Tag, S)
		ShareFile(AppFiles.Dir(AppFiles.EXPORTS), name, "application/json")
		If CurrentTab = "files" Then ShowTab("files")
	Catch
		ShowError("Export failed", LastException.Message)
	End Try
End Sub

Private Sub UseFile(Folder As String, Name As String)
	Dim text As String
	Try
		text = File.ReadString(AppFiles.Dir(Folder), Name)
	Catch
		ShowError("Can't open " & Name, LastException.Message)
		Return
	End Try
	LoadDraftFrom(text, "file " & Name)
End Sub

Private Sub LoadDraftFrom(Text As String, Source As String)
	Dim s As DspState = AppFiles.ParseSettings(Text)
	If s.IsInitialized = False Then
		ShowError("Not a SixTen settings file", Model.LastError)
		Return
	End If
	Dim why As String
	Dim fileModel As DspProfile = Model.ProfileByOutputs(s.Outputs.Size)
	If fileModel.IsInitialized = False Then
		ShowError("Can't use this file", "It has " & s.Outputs.Size & " outputs; supported are the SixTen (10) and the Six Twelve (12).")
		Return
	End If
	If Dev.HasState Then
		why = Model.SameShape(Dev.State, s)
		If why <> "" Then
			ShowError("Can't use this file", "It is for a " & fileModel.Name & ", but the connected DSP is a " & Model.ModelName(Dev.State.Outputs.Size) & ": " & why & ".")
			Return
		End If
	Else
		why = Model.SameShape(Model.FactoryDefaults(fileModel.ProId), s)
		If why <> "" Then
			ShowError("Can't use this file", "It doesn't match the " & fileModel.Name & "'s layout: " & why)
			Return
		End If
	End If
	Dim errs As List = Model.Validate(s)
	If errs.Size > 0 Then
		Wait For (Confirm("Out-of-range values", "This file has values the DSP would refuse: " & Model.JoinList(errs, "; ") & Chr(10) & Chr(10) & "Load it into the draft anyway (Apply will refuse until fixed)?", "Load")) Complete (Ok As Boolean)
		If Ok = False Then Return
	End If
	StopCountdown
	If Dev.HasState Then
		s.PresetNames = Dev.State.PresetNames
		s.PresetCurrent = Dev.State.PresetCurrent
	End If
	Dim namesChanged As Boolean = AppFiles.AdoptNames(Text) 'like the PC GUI: names travel with files
	Draft = s
	HasDraft = True
	DraftSource = Source
	ShowTab("channels")
	RefreshHeader
	Dim n As Int = CurrentChanges.Size
	Dim extra As String = IIf(namesChanged, " Channel/input names taken from the file.", "")
	If Dev.HasState Then
		Toast("Loaded into the draft: " & n & " change(s) compared with the DSP. Review them and press Apply." & extra, "info")
	Else
		Toast("Loaded into the draft. Connect, then press Apply to send it." & extra, "info")
	End If
End Sub

'"New tune from factory defaults": asks which model, preselecting the connected one.
Private Sub NewFromDefaults
	Dim opts As List
	opts.Initialize
	Dim ids As List
	ids.Initialize
	For Each pf As DspProfile In Model.AllProfiles
		opts.Add(pf.Name & "  (" & pf.Outputs & " outputs)")
		ids.Add(pf.ProId)
	Next
	Dim lt As B4XListTemplate
	lt.Initialize
	lt.Options = opts
	Dim pre As Int = 0
	If Dev.Profile.IsInitialized Then pre = ids.IndexOf(Dev.Profile.ProId)
	If pre < 0 Then pre = 0
	lt.SelectedItem = opts.Get(pre)
	Dialog.Title = "Factory defaults for"
	Wait For (Dialog.ShowTemplate(lt, "", "", "Cancel")) Complete (Result As Int)
	Dialog.Title = ""
	If Result <> xui.DialogResponse_Positive Then Return
	Dim idx As Int = opts.IndexOf(lt.SelectedItem)
	If idx < 0 Then Return
	Dim id As Int = ids.Get(idx)
	Dim s As DspState = Model.FactoryDefaults(id)
	Dim name As String = Model.ProfileFor(id).Name
	If Dev.HasState Then
		Dim why As String = Model.SameShape(Dev.State, s)
		If why <> "" Then
			ShowError("Not loaded", name & " defaults don't fit the connected " & Model.ModelName(Dev.State.Outputs.Size) & ": " & why & ".")
			Return
		End If
		s.PresetNames = Dev.State.PresetNames
		s.PresetCurrent = Dev.State.PresetCurrent
	End If
	StopCountdown
	Draft = s
	HasDraft = True
	DraftSource = name & " factory defaults"
	ShowTab("channels")
	RefreshHeader
	Toast("New tune from " & name & " factory defaults in the draft. The fronts take IN1/IN2 here; check the Mixer tab matches your wiring before applying it.", "warn")
End Sub

Private Sub DeleteFile(Folder As String, Name As String)
	Wait For (Confirm("Delete file?", Name, "Delete")) Complete (Ok As Boolean)
	If Ok = False Then Return
	File.Delete(AppFiles.Dir(Folder), Name)
	ShowTab("files")
End Sub

'Lets the user pick a text file; returns its contents or "" if cancelled.
Private Sub PickTextFile(Title As String) As ResumableSub
	Dim text As String = ""
	#If B4A
	cc.Initialize("cc")
	cc.Show("*/*", Title)
	Wait For cc_Result (Success As Boolean, Dir As String, FileName As String)
	If Success = False Then Return ""
	Try
		text = File.ReadString(Dir, FileName)
	Catch
		ShowError("Can't read the file", LastException.Message)
		Return ""
	End Try
	#Else If B4i
	Dim picker As DocumentPickerViewController
	picker.Initialize("picker", Array("public.json", "public.text", "public.data"))
	picker.Show(B4XPages.GetNativeParent(Me))
	Wait For picker_Complete (Success As Boolean, URLs As List)
	If Success = False Or URLs.Size = 0 Then Return ""
	Try
		text = File.ReadString("", URLs.Get(0))
	Catch
		ShowError("Can't read the file", LastException.Message)
		Return ""
	End Try
	#Else If B4J
	Dim fc As FileChooser
	fc.Initialize
	fc.Title = Title
	Dim f As String = fc.ShowOpen(B4XPages.GetNativeParent(Me))
	If f = "" Then Return ""
	text = File.ReadString("", f)
	#End If
	Return text
End Sub

Private Sub ImportFile
	Wait For (PickTextFile("Choose a SixTen settings file (.json)")) Complete (Text As String)
	If Text = "" Then Return
	Dim s As DspState = AppFiles.ParseSettings(Text)
	If s.IsInitialized = False Then
		ShowError("Not a SixTen settings file", Model.LastError)
		Return
	End If
	Dim saved As String = AppFiles.Stamp & "-imported.json"
	File.WriteString(AppFiles.Dir(AppFiles.EXPORTS), saved, Text)
	LoadDraftFrom(Text, "file " & saved)
End Sub

Private Sub ShareFile(Dir As String, Name As String, Mime As String)
	#If B4A
	Try
		Dim sharedDir As String = File.Combine(File.DirInternal, "shared")
		File.MakeDir(File.DirInternal, "shared")
		File.Copy(Dir, Name, sharedDir, Name)
		Dim f As JavaObject
		f.InitializeNewInstance("java.io.File", Array(sharedDir, Name))
		Dim fp As JavaObject
		fp.InitializeStatic("androidx.core.content.FileProvider")
		Dim ctx As JavaObject
		ctx.InitializeContext
		Dim uri As Object = fp.RunMethod("getUriForFile", Array(ctx, Application.PackageName & ".provider", f))
		Dim send As Intent
		send.Initialize("android.intent.action.SEND", "")
		send.SetType(Mime)
		Dim jin As JavaObject = send
		jin.RunMethod("putExtra", Array("android.intent.extra.STREAM", uri))
		send.PutExtra("android.intent.extra.SUBJECT", Name)
		send.Flags = 1 'FLAG_GRANT_READ_URI_PERMISSION
		Dim jIntent As JavaObject
		jIntent.InitializeStatic("android.content.Intent")
		Dim chooser As Intent = jIntent.RunMethod("createChooser", Array(send, "Share " & Name))
		StartActivity(chooser)
	Catch
		ShowError("Share failed", LastException.Message)
	End Try
	#Else If B4i
	Dim no As NativeObject
	Dim url As Object = no.Initialize("NSURL").RunMethod("fileURLWithPath:", Array(File.Combine(Dir, Name)))
	Dim avc As ActivityViewController
	avc.Initialize("avc", Array(url))
	avc.Show(B4XPages.GetNativeParent(Me), Root)
	#Else If B4J
	Toast("Saved: " & File.Combine(Dir, Name), "info")
	#End If
End Sub

' --- self tests ----------------------------------------------------------------------------------------

Private Sub ReadAsset(Name As String) As String
	Try
		If File.Exists(File.DirAssets, Name) Then Return File.ReadString(File.DirAssets, Name)
	Catch
		AppLog.Warn("asset " & Name & ": " & LastException.Message)
	End Try
	Return ""
End Sub

Private Sub RunSelfTests
	SetBusy("Running self tests")
	Sleep(50)
	Dim r As Map = SelfTest.RunAll(ReadAsset("sample-fixture.json"), ReadAsset("capture-readall.txt"), ReadAsset("capture-expected.json"))
	TestLines = r.Get("lines")
	For Each l As String In TestLines
		AppLog.Info("selftest " & l)
	Next
	SetBusy("")
	ShowTab("more")
	Dim failed As Int = r.Get("failed")
	Toast("Self tests: " & r.Get("passed") & " passed, " & failed & " failed.", IIf(failed = 0, "info", "error"))
End Sub

' --- hooks for the B4J screenshot harness (harmless on phones) ----------------------------------------

Public Sub TestIsLoaded As Boolean
	Return HasDraft And Dev.HasState And Applying = False
End Sub

Public Sub TestShowTab(Name As String)
	ShowTab(Name)
End Sub

Public Sub TestSelectEq(Ch As Int, Band As Int)
	EqCh = Ch
	SelBand = Band
End Sub

Public Sub TestRewPreview(Text As String, Name As String)
	ShowRewPreview(Text, Name)
End Sub

Public Sub TestChangeCount As Int
	Return CurrentChanges.Size
End Sub

'Applies like the Apply button, then simulates a drag of the selected EQ band.
Public Sub TestApplyAndDrag As ResumableSub
	DoApply(True)
	Sleep(100)
	Do While Applying
		Sleep(50)
	Loop
	Dim applied As Int = CurrentChanges.Size
	EqGraph_Drag(SelBand, CreateMap("phase": "down", "freq": 315, "gain": 3))
	EqGraph_Drag(SelBand, CreateMap("phase": "move", "freq": 400, "gain": -5))
	EqGraph_Drag(SelBand, CreateMap("phase": "up", "freq": 400, "gain": -5))
	Return Array As Int(applied, CurrentChanges.Size)
End Sub

Public Sub TestGenreDialog
	TestSavedDraft = Draft 'the dialog refuses unsent changes: set the harness's edits aside
	Draft = Model.CopyState(Dev.State)
	RefreshHeader
	GenreDialog
End Sub

Public Sub TestCloseDialog
	If Dialog.Visible Then Dialog.Close(xui.DialogResponse_Cancel)
	If TestSavedDraft.IsInitialized Then
		Draft = TestSavedDraft
		Dim none As DspState
		TestSavedDraft = none
		RefreshHeader
	End If
End Sub

'Runs the genre presets like the dialog's "Create them"; returns the memory names afterwards.
Public Sub TestGenreRun As ResumableSub
	Draft = Model.CopyState(Dev.State) 'like Undo all: the dialog refuses unsent changes
	Wait For (GenreRun(Genres.DefaultPlan)) Complete (Ok As Boolean)
	Dim names As StringBuilder
	names.Initialize
	For slot = 2 To 7
		names.Append(Dev.State.PresetNames.GetDefault(slot, "?")).Append(IIf(slot < 7, ", ", ""))
	Next
	Return IIf(Ok, "ok", "FAILED") & ": " & names.ToString & "; changes in the draft: " & CurrentChanges.Size
End Sub

Public Sub TestShowPassword
	PasswordShow
End Sub

Public Sub TestHideToast
	ToastSession = ToastSession + 1
	If pnlToast.IsInitialized Then pnlToast.Visible = False
End Sub

Public Sub TestSetEdit(Path As String, Value As Object)
	SetEdit(Path, Value)
End Sub

Public Sub TestRootSnapshot As B4XBitmap
	Return Root.Snapshot
End Sub

'The whole scrolling content (not just the visible part), with its true size.
Public Sub TestContentSnapshot As B4XBitmap
	Return Inner.Snapshot
End Sub
