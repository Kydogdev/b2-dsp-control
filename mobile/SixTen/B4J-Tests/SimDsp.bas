B4J=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=10.3
@EndOfDesignText@
'SimDsp - the device side of the protocol (port of sixten/sim.py SimDsp), for the B4J tests.
'Replies are encoded here independently of Model's decoders.

Sub Class_Globals
	Public ProId As Int = 0xF135
	Public S As DspState 'live settings
	Public Mem As Map 'slot (2..7) -> DspState, the per-memory groups
	Public B1 As Int
	Public RejectCmd As Int = -1 'answer this set with ACK status 01
	Public StrictNameLen As Int = 20 'PRESET_SAVE name length the device accepts
	Public Applied As List 'cmds of every set that took effect
	Public Received As List 'cmds of every frame received
	Public Password As String = "000000"
End Sub

Public Sub Initialize
	SetModel(0xF135)
End Sub

'Becomes a SixTen (0xF135) or Six Twelve (0xF137) at factory settings; any other ProId keeps
'SixTen-shaped settings (to test refusals).
Public Sub SetModel(Id As Int)
	ProId = Id
	S = Model.FactoryDefaults(Id)
	S.PresetStartup = 2
	S.PresetCurrent = 2
	S.PresetValid = 0xFC
	For i = 2 To 7
		S.PresetNames.Put(i, "" & (i - 1))
	Next
	Mem.Initialize
	For i = 2 To 7
		Mem.Put(i, Model.CopyState(S))
	Next
	If Applied.IsInitialized = False Then Applied.Initialize
	If Received.IsInitialized = False Then Received.Initialize
End Sub

'Returns the encoded reply frame, or an empty array when the device stays silent.
Public Sub Handle(F As DspFrame) As Byte()
	Dim none(0) As Byte
	Received.Add(F.Cmd)
	If F.Addr <> Proto.BROADCAST And F.Addr <> ProId Then Return none
	Dim c As Int = F.Cmd
	Dim p() As Byte = F.Payload
	Dim st As DspState = S
	If (c = Proto.CMD_GAIN_MULTI_GET Or c = Proto.CMD_DELAY_MULTI_GET Or c = Proto.CMD_HPF_MULTI_GET Or c = Proto.CMD_LPF_MULTI_GET _
		Or c = Proto.CMD_LIMIT_MULTI_GET Or c = Proto.CMD_EQ_MULTI_GET Or c = Proto.CMD_EQ_IN_MULTI_GET) And p.Length > 0 Then
		If Mem.ContainsKey(Proto.U8(p, 0)) Then st = Mem.Get(Proto.U8(p, 0))
	End If
	Dim r As List
	r.Initialize
	If c = Proto.CMD_DEV_INFO_GET Then
		U16(r, ProId)
		r.AddAll(Array(1, 1, 0, 15, 25, 9, 3))
		Return Reply(c, r)
	End If
	If F.Addr = Proto.BROADCAST Then Return none
	Select c
		Case Proto.CMD_PRESET_INFO_GET
			r.AddAll(Array(st.PresetStartup, st.PresetCurrent))
			U16(r, st.PresetValid)
			Return Reply(c, r)
		Case Proto.CMD_PRESET_NAME_MULTI_GET
			r.Add(st.PresetNames.Size)
			For Each k As Int In st.PresetNames.Keys
				r.Add(k)
				Dim nb() As Byte = st.PresetNames.Get(k).As(String).GetBytes("ASCII")
				For i = 0 To 19
					If i < nb.Length Then r.Add(nb(i)) Else r.Add(32)
				Next
			Next
			Return Reply(c, r)
		Case Proto.CMD_GAIN_MULTI_GET
			r.AddAll(Array(p(0), st.Outputs.Size))
			For Each o As DspOutput In st.Outputs
				U16(r, Model.X100(o.GainDb))
				r.Add(B(o.Mute))
				r.Add(B(o.Phase))
			Next
			Return Reply(c, r)
		Case Proto.CMD_DELAY_MULTI_GET
			r.AddAll(Array(p(0), st.Outputs.Size))
			For Each o As DspOutput In st.Outputs
				U16(r, Model.X100(o.DelayMs))
				r.Add(B(o.DelayBypass))
			Next
			Return Reply(c, r)
		Case Proto.CMD_HPF_MULTI_GET, Proto.CMD_LPF_MULTI_GET
			r.AddAll(Array(p(0), st.Outputs.Size))
			For Each o As DspOutput In st.Outputs
				Dim fl As DspFilter = o.Lpf
				If c = Proto.CMD_HPF_MULTI_GET Then fl = o.Hpf
				U16(r, fl.Freq)
				r.Add(fl.FType)
				r.Add(B(Not(fl.Enabled)))
			Next
			Return Reply(c, r)
		Case Proto.CMD_LIMIT_MULTI_GET
			r.AddAll(Array(p(0), st.Outputs.Size))
			For Each o As DspOutput In st.Outputs
				U16(r, o.Limiter.ThresholdDb)
				U16(r, Round(o.Limiter.AttackMs * 10))
				U16(r, o.Limiter.ReleaseMs)
			Next
			Return Reply(c, r)
		Case Proto.CMD_MIXER_MULTI_GET
			r.Add(st.Outputs.Size)
			For Each o As DspOutput In st.Outputs
				r.Add(o.Mix.Size)
				r.AddAll(o.Mix)
			Next
			Return Reply(c, r)
		Case Proto.CMD_EQ_MULTI_GET, Proto.CMD_EQ_IN_MULTI_GET
			Dim bands As List = st.InputEq
			If c = Proto.CMD_EQ_MULTI_GET Then
				Dim oo As DspOutput = st.Outputs.Get(Proto.U8(p, 1))
				bands = oo.Eq
			End If
			r.AddAll(Array(p(0), p(1), bands.Size, 0))
			For Each eb As EqBand In bands
				U16(r, eb.Freq)
				U16(r, Model.X100(eb.GainDb))
				U16(r, Model.X100(eb.Q))
				r.Add(eb.BType)
				r.Add(B(eb.Bypass))
			Next
			Return Reply(c, r)
		Case Proto.CMD_MASTERVOL_GET
			U16(r, Model.X100(st.Master.GainDb))
			r.Add(B(st.Master.Mute))
			r.Add(B(st.Master.Phase))
			Return Reply(c, r)
		Case Proto.CMD_NG_GET
			U16(r, st.NgThreshold)
			r.Add(B(Not(st.NgEnabled)))
			Return Reply(c, r)
		Case Proto.CMD_SRC_ATTEN_GET
			r.Add(st.SrcAtten)
			Return Reply(c, r)
		Case Proto.CMD_VOLTAGE_GET
			U16(r, 1384)
			Return Reply(c, r)
		Case Proto.CMD_PASSWORD_GET
			Dim pw() As Byte = Model.PasswordPayload(Password)
			For Each pb As Byte In pw
				r.Add(pb)
			Next
			Return Reply(c, r)
	End Select

	'sets
	If c = RejectCmd Then Return Reply(Proto.CMD_ACK, Array(1))
	Select c
		Case Proto.CMD_GAIN_SET
			Dim o As DspOutput = S.Outputs.Get(Proto.U8(p, 1))
			o.GainDb = Proto.S16(p, 2) / 100
			o.Mute = Proto.U8(p, 4) <> 0
			o.Phase = Proto.U8(p, 5) <> 0
		Case Proto.CMD_DELAY_SET
			Dim o As DspOutput = S.Outputs.Get(Proto.U8(p, 1))
			o.DelayMs = Proto.U16(p, 2) / 100
			o.DelayBypass = Proto.U8(p, 4) <> 0
		Case Proto.CMD_HPF_SET, Proto.CMD_LPF_SET
			Dim o As DspOutput = S.Outputs.Get(Proto.U8(p, 1))
			Dim nf As DspFilter = Model.NewFilter(Proto.U16(p, 2), Proto.U8(p, 4), Proto.U8(p, 5) = 0)
			If c = Proto.CMD_HPF_SET Then o.Hpf = nf Else o.Lpf = nf
		Case Proto.CMD_LIMIT_SET
			Dim o As DspOutput = S.Outputs.Get(Proto.U8(p, 1))
			o.Limiter = Model.NewLimiter(Proto.S16(p, 2), Proto.U16(p, 4) / 10, Proto.U16(p, 6))
		Case Proto.CMD_EQ_SET, Proto.CMD_EQ_IN_SET
			Dim nb2 As EqBand = Model.NewBand(Proto.U16(p, 4), Proto.S16(p, 6) / 100, Proto.U16(p, 8) / 100, Proto.U8(p, 10), Proto.U8(p, 11) <> 0)
			If c = Proto.CMD_EQ_SET Then
				Dim o As DspOutput = S.Outputs.Get(Proto.U8(p, 1))
				o.Eq.Set(Proto.U8(p, 2), nb2)
			Else
				S.InputEq.Set(Proto.U8(p, 2), nb2)
			End If
		Case Proto.CMD_MIXER_SET
			Dim o As DspOutput = S.Outputs.Get(Proto.U8(p, 0))
			Dim mx As List
			mx.Initialize
			For i = 0 To Proto.U8(p, 1) - 1
				mx.Add(Proto.U8(p, 2 + i))
			Next
			o.Mix = mx
		Case Proto.CMD_MASTERVOL_SET
			S.Master = Model.NewMaster(Proto.S16(p, 0) / 100, Proto.U8(p, 2) <> 0, Proto.U8(p, 3) <> 0)
		Case Proto.CMD_NG_SET
			S.NgThreshold = Proto.S16(p, 0)
			S.NgEnabled = Proto.U8(p, 2) = 0
		Case Proto.CMD_SRC_ATTEN_SET
			S.SrcAtten = Proto.U8(p, 0)
		Case Proto.CMD_PASSWORD_SET
			If p.Length <> 8 Then Return Reply(Proto.CMD_ACK, Array(1))
			Password = Model.DecodePassword(p)
		Case Proto.CMD_PRESET_LOAD
			Dim slot As Int = Proto.U8(p, 0)
			If Mem.ContainsKey(slot) = False Then Return Reply(Proto.CMD_ACK, Array(2))
			Dim src As DspState = Model.CopyState(Mem.Get(slot))
			For i = 0 To S.Outputs.Size - 1 'per-memory groups only; the mixer stays
				Dim so As DspOutput = src.Outputs.Get(i)
				Dim lo As DspOutput = S.Outputs.Get(i)
				so.Mix = lo.Mix
			Next
			S.Outputs = src.Outputs
			S.InputEq = src.InputEq
			S.PresetCurrent = slot
		Case Proto.CMD_PRESET_SAVE
			If p.Length <> 1 + StrictNameLen Then Return Reply(Proto.CMD_ACK, Array(1))
			Dim slot As Int = Proto.U8(p, 0)
			Mem.Put(slot, Model.CopyState(S))
			S.PresetNames.Put(slot, BytesToString(p, 1, 20, "ASCII").Trim)
			S.PresetCurrent = slot
		Case Else
			Log("sim: unknown cmd " & Proto.CmdName(c))
			Return none
	End Select
	Applied.Add(c)
	Return Reply(Proto.CMD_ACK, Array(0))
End Sub

Private Sub B(V As Boolean) As Int
	If V Then Return 1
	Return 0
End Sub

Private Sub U16(R As List, V As Int)
	R.Add(Bit.And(V, 0xFF))
	R.Add(Bit.And(Bit.ShiftRight(V, 8), 0xFF))
End Sub

Private Sub Reply(Cmd As Int, Payload As List) As Byte()
	B1 = Bit.And(B1 + 1, 0xFF)
	Dim f() As Byte = Proto.Encode(ProId, Cmd, Proto.BytesOf(Payload))
	f(1) = Proto.ToByte(B1) 'the real DSP puts a reply counter here
	Return f
End Sub
