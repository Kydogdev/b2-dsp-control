B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=StaticCode
Version=13.1
@EndOfDesignText@
'Proto - frame encoding for the SixTen DSP (PROTOCOL.md section 2). Pure logic, no BLE.
'
'Frame layout, all integers little-endian:
'    55 | b1 | addr u16 | cmd u16 | len u16 | payload[len] | checksum u16
'checksum = -(sum of payload bytes) mod 65536. b1 is FF from the phone; the DSP sends a
'reply counter there, which is ignored.

Sub Process_Globals
	Type DspFrame (B1 As Int, Addr As Int, Cmd As Int, Payload() As Byte)

	Public Const SYNC As Int = 0x55
	Public Const HOST_B1 As Int = 0xFF
	Public Const BROADCAST As Int = 0xFFFF
	Public Const SIXTEN_PROID As Int = 0xF135
	Public Const SIXTWELVE_PROID As Int = 0xF137
	Public Const HEADER_LEN As Int = 8
	Public Const MAX_PAYLOAD As Int = 1024 'largest real reply is 252 bytes
	Public Const CHUNK_SIZE As Int = 20

	Public Const CMD_ACK As Int = 0x0001
	Public Const CMD_DEV_INFO_GET As Int = 0x0003
	Public Const CMD_PASSWORD_GET As Int = 0x0005
	Public Const CMD_PASSWORD_SET As Int = 0x0006
	Public Const CMD_PRESET_INFO_GET As Int = 0x0101
	Public Const CMD_PRESET_NAME_MULTI_GET As Int = 0x0104
	Public Const CMD_PRESET_SAVE As Int = 0x0105
	Public Const CMD_PRESET_LOAD As Int = 0x0106
	Public Const CMD_GAIN_MULTI_GET As Int = 0x0202
	Public Const CMD_GAIN_SET As Int = 0x0301
	Public Const CMD_DELAY_MULTI_GET As Int = 0x0402
	Public Const CMD_DELAY_SET As Int = 0x0501
	Public Const CMD_EQ_MULTI_GET As Int = 0x0602
	Public Const CMD_EQ_IN_MULTI_GET As Int = 0x0604
	Public Const CMD_EQ_SET As Int = 0x0701
	Public Const CMD_EQ_MULTI_SET As Int = 0x0702
	Public Const CMD_EQ_IN_SET As Int = 0x0705
	Public Const CMD_HPF_MULTI_GET As Int = 0x0802
	Public Const CMD_HPF_SET As Int = 0x0901
	Public Const CMD_LPF_MULTI_GET As Int = 0x0A02
	Public Const CMD_LPF_SET As Int = 0x0B01
	Public Const CMD_MASTERVOL_GET As Int = 0x1001
	Public Const CMD_MASTERVOL_SET As Int = 0x1101
	Public Const CMD_NG_GET As Int = 0x1401
	Public Const CMD_NG_SET As Int = 0x1501
	Public Const CMD_MIXER_MULTI_GET As Int = 0x1802
	Public Const CMD_MIXER_SET As Int = 0x1901
	Public Const CMD_SRC_ATTEN_GET As Int = 0x1B01
	Public Const CMD_SRC_ATTEN_SET As Int = 0x1C01
	Public Const CMD_LIMIT_MULTI_GET As Int = 0x1D02
	Public Const CMD_LIMIT_SET As Int = 0x1E01
	Public Const CMD_VOLTAGE_GET As Int = 0x2001

	Private Names As Map
	Private SetCmds As Map
End Sub

Private Sub EnsureTables
	If Names.IsInitialized Then Return
	Names.Initialize
	Names.Put(CMD_ACK, "ACK")
	Names.Put(CMD_DEV_INFO_GET, "DEV_INFO_GET")
	Names.Put(CMD_PASSWORD_GET, "PASSWORD_GET")
	Names.Put(CMD_PASSWORD_SET, "PASSWORD_SET")
	Names.Put(CMD_PRESET_INFO_GET, "PRESET_INFO_GET")
	Names.Put(CMD_PRESET_NAME_MULTI_GET, "PRESET_NAME_MULTI_GET")
	Names.Put(CMD_PRESET_SAVE, "PRESET_SAVE")
	Names.Put(CMD_PRESET_LOAD, "PRESET_LOAD")
	Names.Put(CMD_GAIN_MULTI_GET, "GAIN_MULTI_GET")
	Names.Put(CMD_GAIN_SET, "GAIN_SET")
	Names.Put(CMD_DELAY_MULTI_GET, "DELAY_MULTI_GET")
	Names.Put(CMD_DELAY_SET, "DELAY_SET")
	Names.Put(CMD_EQ_MULTI_GET, "EQ_MULTI_GET")
	Names.Put(CMD_EQ_IN_MULTI_GET, "EQ_IN_MULTI_GET")
	Names.Put(CMD_EQ_SET, "EQ_SET")
	Names.Put(CMD_EQ_MULTI_SET, "EQ_MULTI_SET")
	Names.Put(CMD_EQ_IN_SET, "EQ_IN_SET")
	Names.Put(CMD_HPF_MULTI_GET, "HPF_MULTI_GET")
	Names.Put(CMD_HPF_SET, "HPF_SET")
	Names.Put(CMD_LPF_MULTI_GET, "LPF_MULTI_GET")
	Names.Put(CMD_LPF_SET, "LPF_SET")
	Names.Put(CMD_MASTERVOL_GET, "MASTERVOL_GET")
	Names.Put(CMD_MASTERVOL_SET, "MASTERVOL_SET")
	Names.Put(CMD_NG_GET, "NG_GET")
	Names.Put(CMD_NG_SET, "NG_SET")
	Names.Put(CMD_MIXER_MULTI_GET, "MIXER_MULTI_GET")
	Names.Put(CMD_MIXER_SET, "MIXER_SET")
	Names.Put(CMD_SRC_ATTEN_GET, "SRC_ATTEN_GET")
	Names.Put(CMD_SRC_ATTEN_SET, "SRC_ATTEN_SET")
	Names.Put(CMD_LIMIT_MULTI_GET, "LIMIT_MULTI_GET")
	Names.Put(CMD_LIMIT_SET, "LIMIT_SET")
	Names.Put(CMD_VOLTAGE_GET, "VOLTAGE_GET")
	SetCmds.Initialize
	For Each c As Int In Array As Int(CMD_PASSWORD_SET, CMD_PRESET_SAVE, CMD_PRESET_LOAD, CMD_GAIN_SET, _
			CMD_DELAY_SET, CMD_EQ_SET, CMD_EQ_MULTI_SET, CMD_EQ_IN_SET, CMD_HPF_SET, CMD_LPF_SET, _
			CMD_MASTERVOL_SET, CMD_NG_SET, CMD_MIXER_SET, CMD_SRC_ATTEN_SET, CMD_LIMIT_SET)
		SetCmds.Put(c, True)
	Next
End Sub

Public Sub CmdName(Cmd As Int) As String
	EnsureTables
	If Names.ContainsKey(Cmd) Then Return Names.Get(Cmd)
	Return "0x" & Hex4(Cmd)
End Sub

'Sets are answered by an ACK frame (cmd 0x0001); gets by a frame with the same cmd.
Public Sub IsSet(Cmd As Int) As Boolean
	EnsureTables
	Return SetCmds.ContainsKey(Cmd)
End Sub

Public Sub ExpectedReply(Cmd As Int) As Int
	If IsSet(Cmd) Then Return CMD_ACK
	Return Cmd
End Sub

'Multi gets/sets and preset load get the longer timeout (BleOpt.java:258-351).
Public Sub IsMulti(Cmd As Int) As Boolean
	If Cmd = CMD_PRESET_LOAD Or Cmd = CMD_EQ_IN_MULTI_GET Then Return True
	Return Cmd > 0x0100 And Bit.And(Cmd, 0xFF) = 0x02
End Sub

Public Sub Checksum(P() As Byte) As Int
	Dim s As Int = 0
	For i = 0 To P.Length - 1
		s = s + Bit.And(P(i), 0xFF)
	Next
	Return Bit.And(-s, 0xFFFF)
End Sub

Public Sub Encode(Addr As Int, Cmd As Int, Payload() As Byte) As Byte()
	Dim n As Int = Payload.Length
	Dim b(HEADER_LEN + n + 2) As Byte
	b(0) = SYNC
	b(1) = HOST_B1
	PutU16(b, 2, Addr)
	PutU16(b, 4, Cmd)
	PutU16(b, 6, n)
	CopyBytes(Payload, 0, b, HEADER_LEN, n)
	PutU16(b, HEADER_LEN + n, Checksum(Payload))
	Return b
End Sub

Public Sub MakeFrame(B1 As Int, Addr As Int, Cmd As Int, Payload() As Byte) As DspFrame
	Dim f As DspFrame
	f.Initialize
	f.B1 = B1
	f.Addr = Addr
	f.Cmd = Cmd
	f.Payload = Payload
	Return f
End Sub

Public Sub FrameToString(F As DspFrame) As String
	Return $"${CmdName(F.Cmd)} addr=${Hex4(F.Addr)} b1=${Hex2(F.B1)} len=${F.Payload.Length} [${ToHex(F.Payload)}]"$
End Sub

'Splits data into pieces of at most Size bytes. Returns a List of Byte().
Public Sub Chunks(Data() As Byte, Size As Int) As List
	Dim out As List
	out.Initialize
	Dim i As Int = 0
	Do While i < Data.Length
		Dim n As Int = Min(Size, Data.Length - i)
		Dim c(n) As Byte
		CopyBytes(Data, i, c, 0, n)
		out.Add(c)
		i = i + n
	Loop
	Return out
End Sub

' --- byte helpers ---------------------------------------------------------------------

Public Sub U8(B() As Byte, Off As Int) As Int
	Return Bit.And(B(Off), 0xFF)
End Sub

Public Sub U16(B() As Byte, Off As Int) As Int
	Return Bit.Or(Bit.And(B(Off), 0xFF), Bit.ShiftLeft(Bit.And(B(Off + 1), 0xFF), 8))
End Sub

Public Sub S16(B() As Byte, Off As Int) As Int
	Dim v As Int = U16(B, Off)
	If v >= 32768 Then v = v - 65536
	Return v
End Sub

Public Sub PutU16(B() As Byte, Off As Int, V As Int)
	B(Off) = ToByte(V)
	B(Off + 1) = ToByte(Bit.ShiftRight(V, 8))
End Sub

'The low 8 bits of V as a (signed) B4X Byte.
Public Sub ToByte(V As Int) As Byte
	Dim x As Int = Bit.And(V, 0xFF)
	If x > 127 Then x = x - 256
	Return x
End Sub

Public Sub CopyBytes(Src() As Byte, SrcOff As Int, Dst() As Byte, DstOff As Int, Count As Int)
	For i = 0 To Count - 1
		Dst(DstOff + i) = Src(SrcOff + i)
	Next
End Sub

Public Sub SubBytes(Src() As Byte, Off As Int, Count As Int) As Byte()
	Dim b(Max(0, Count)) As Byte
	CopyBytes(Src, Off, b, 0, Count)
	Return b
End Sub

Public Sub BytesEqual(A() As Byte, B() As Byte) As Boolean
	If A.Length <> B.Length Then Return False
	For i = 0 To A.Length - 1
		If A(i) <> B(i) Then Return False
	Next
	Return True
End Sub

Public Sub Concat(A() As Byte, B() As Byte) As Byte()
	Dim r(A.Length + B.Length) As Byte
	CopyBytes(A, 0, r, 0, A.Length)
	CopyBytes(B, 0, r, A.Length, B.Length)
	Return r
End Sub

'Builds a byte array from a list of Ints (each taken mod 256).
Public Sub BytesOf(Values As List) As Byte()
	Dim b(Values.Size) As Byte
	For i = 0 To Values.Size - 1
		b(i) = ToByte(Values.Get(i))
	Next
	Return b
End Sub

Public Sub ToHex(B() As Byte) As String
	Dim sb As StringBuilder
	sb.Initialize
	For i = 0 To B.Length - 1
		If i > 0 Then sb.Append(" ")
		sb.Append(Hex2(Bit.And(B(i), 0xFF)))
	Next
	Return sb.ToString
End Sub

'"55 ff 35 f1" (spaces optional, any case) -> bytes
Public Sub FromHex(S As String) As Byte()
	Dim clean As String = S.Replace(" ", "").Replace(Chr(9), "").Replace(Chr(13), "").Replace(Chr(10), "")
	Dim n As Int = clean.Length / 2
	Dim b(n) As Byte
	For i = 0 To n - 1
		b(i) = ToByte(Bit.ParseInt(clean.SubString2(i * 2, i * 2 + 2), 16))
	Next
	Return b
End Sub

Public Sub Hex2(V As Int) As String
	Dim s As String = Bit.ToHexString(Bit.And(V, 0xFF)).ToUpperCase
	If s.Length < 2 Then s = "0" & s
	Return s
End Sub

Public Sub Hex4(V As Int) As String
	Dim s As String = Bit.ToHexString(Bit.And(V, 0xFFFF)).ToUpperCase
	Do While s.Length < 4
		s = "0" & s
	Loop
	Return s
End Sub
