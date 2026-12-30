B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=13.1
@EndOfDesignText@
'FrameParser - byte-stream reassembler (a port of sixten/protocol.py FrameParser).
'
'Feed it notification chunks; it returns the complete frames (List of DspFrame).
'Unlike the old app it keeps bytes that follow a frame, resyncs on bad data from the
'byte after the bad 0x55, caps the length so garbage can't stall it, and skips the zero
'padding the DSP puts at the end of its last 20-byte notification.

Sub Class_Globals
	Private buf() As Byte
	Private n As Int
	Public Dropped As Int 'bytes discarded while resyncing (padding counts too)
	Public BadChecksums As Int
End Sub

Public Sub Initialize
	Dim buf(2048) As Byte
	n = 0
End Sub

Public Sub Reset
	n = 0
End Sub

Public Sub getBuffered As Int
	Return n
End Sub

Public Sub Feed(Data() As Byte) As List
	Append(Data)
	Dim frames As List
	frames.Initialize
	Do While True
		Dim start As Int = IndexOfSync
		If start < 0 Then
			Dropped = Dropped + n
			n = 0
			Exit
		End If
		If start > 0 Then
			Dropped = Dropped + start
			Consume(start)
		End If
		If n < Proto.HEADER_LEN Then Exit
		Dim length As Int = Proto.U16(buf, 6)
		If length > Proto.MAX_PAYLOAD Then
			Dropped = Dropped + 1
			Consume(1)
			Continue
		End If
		Dim total As Int = Proto.HEADER_LEN + length + 2
		If n < total Then Exit
		Dim payload() As Byte = Proto.SubBytes(buf, Proto.HEADER_LEN, length)
		If Proto.U16(buf, Proto.HEADER_LEN + length) <> Proto.Checksum(payload) Then
			BadChecksums = BadChecksums + 1
			Dropped = Dropped + 1
			Consume(1)
			Continue
		End If
		Dim f As DspFrame = Proto.MakeFrame(Proto.U8(buf, 1), Proto.U16(buf, 2), Proto.U16(buf, 4), payload)
		Consume(total)
		frames.Add(f)
	Loop
	Return frames
End Sub

Private Sub Append(Data() As Byte)
	If n + Data.Length > buf.Length Then
		Dim nb(Max(buf.Length * 2, n + Data.Length)) As Byte
		Proto.CopyBytes(buf, 0, nb, 0, n)
		buf = nb
	End If
	Proto.CopyBytes(Data, 0, buf, n, Data.Length)
	n = n + Data.Length
End Sub

Private Sub IndexOfSync As Int
	For i = 0 To n - 1
		If Bit.And(buf(i), 0xFF) = Proto.SYNC Then Return i
	Next
	Return -1
End Sub

Private Sub Consume(Count As Int)
	For i = Count To n - 1
		buf(i - Count) = buf(i)
	Next
	n = n - Count
End Sub
