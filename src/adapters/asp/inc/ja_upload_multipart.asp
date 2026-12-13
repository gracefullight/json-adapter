<%
' Multipart/form-data parser for Classic ASP.
' Parses the raw request body (byte array from Request.BinaryRead) using
' ADODB.Stream. No third-party upload component required.
'
' Returns a Dictionary:
'   parts("error") = "" on success, or message
'   parts("file")  = Dictionary { filename, bytes } (first file field named "file")
'   parts("<name>") = Dictionary { value } for text fields
'
' Boundary and header positions are found on the byte array itself
' (InStrB over a byte needle), never by converting the whole body to
' text: 1-based byte positions from InStrB are directly byte offsets
' into bodyBytes. Only each part's small header block is converted to
' text (windows-1252, via a CopyTo slice of the binary stream). Part
' content is still sliced out of the binary stream by byte offset
' (JaStreamSliceBytes/JaStreamSliceText), so no file byte ever passes
' through a text conversion.

Function JaParseMultipart(bodyBytes, boundary)
    Dim result
    Set result = Server.CreateObject("Scripting.Dictionary")
    result.Add "error", ""

    On Error Resume Next

    Dim bodyStream
    Set bodyStream = Server.CreateObject("ADODB.Stream")
    bodyStream.Mode = 3
    bodyStream.Type = 1 ' binary
    bodyStream.Open
    bodyStream.Write bodyBytes
    If Err.Number <> 0 Then
        result("error") = "failed to read upload body: " & Err.Description
        Err.Clear
        bodyStream.Close
        Set bodyStream = Nothing
        On Error GoTo 0
        Set JaParseMultipart = result
        Exit Function
    End If

    ' Byte needles for the delimiter and the header terminator, built
    ' through a windows-1252 text stream (single-byte charset: one
    ' character is one byte, and every delimiter byte is ASCII).
    Dim delim, delimBytes, closeSeq, closeBytes, crlfBytes, crlfCrlfBytes
    delim = "--" & boundary
    closeSeq = delim & "--"
    delimBytes = JaTextToBytes(delim)
    closeBytes = JaTextToBytes(closeSeq)
    crlfBytes = JaTextToBytes(vbCrLf)
    crlfCrlfBytes = JaTextToBytes(vbCrLf & vbCrLf)
    If Err.Number <> 0 Then
        result("error") = "failed to read upload body: " & Err.Description
        Err.Clear
        bodyStream.Close
        Set bodyStream = Nothing
        On Error GoTo 0
        Set JaParseMultipart = result
        Exit Function
    End If

    Dim bodyLen, delimLen, closeLen
    bodyLen = LenB(bodyBytes)
    delimLen = LenB(delimBytes)
    closeLen = LenB(closeBytes)

    Dim pos, nextPos, headerEnd, contentStart, contentLen, headerText
    pos = InStrB(1, bodyBytes, delimBytes, vbBinaryCompare)
    If pos = 0 Then
        result("error") = "multipart boundary not found"
        On Error GoTo 0
        bodyStream.Close
        Set bodyStream = Nothing
        Set JaParseMultipart = result
        Exit Function
    End If

    Do
        pos = pos + delimLen
        ' skip CRLF after boundary
        If JaBytesEqual(MidB(bodyBytes, pos, 2), crlfBytes) Then pos = pos + 2

        If JaBytesEqual(MidB(bodyBytes, pos - delimLen, closeLen), closeBytes) Then Exit Do

        nextPos = InStrB(pos, bodyBytes, delimBytes, vbBinaryCompare)
        If nextPos = 0 Then Exit Do

        headerEnd = InStrB(pos, bodyBytes, crlfCrlfBytes, vbBinaryCompare)
        If headerEnd > 0 Then
            ' The header terminator must belong to THIS part, not a
            ' later one: a part without one yields no content.
            If headerEnd < nextPos Then
                headerText = JaStreamSliceHeaderText(bodyStream, pos - 1, headerEnd - pos)
                ' Content starts right after the header's CRLF CRLF and
                ' ends before the CRLF preceding the next boundary (the
                ' two bytes just before nextPos). An empty part has
                ' length 0; a content trailing CRLF of its own survives,
                ' because exactly one CRLF is the separator.
                contentStart = headerEnd + 4
                contentLen = nextPos - contentStart - 2
                If contentLen < 0 Then contentLen = 0

                Dim fieldName, fileName, contentType
                fieldName = JaMultipartHeaderParam(headerText, "name")
                fileName = JaMultipartFilename(headerText)
                contentType = JaMultipartContentType(headerText)

                If fieldName <> "" Then
                    If fileName <> "" Then
                        Dim fileDict
                        Set fileDict = Server.CreateObject("Scripting.Dictionary")
                        fileDict.Add "filename", fileName
                        fileDict.Add "content_type", contentType
                        ' contentStart is 1-based; Position is 0-based.
                        fileDict.Add "bytes", JaStreamSliceBytes(bodyStream, contentStart - 1, contentLen)
                        If result.Exists("file") Then result.Remove "file"
                        result.Add "file", fileDict
                    Else
                        Dim textDict
                        Set textDict = Server.CreateObject("Scripting.Dictionary")
                        textDict.Add "value", JaStreamSliceText(bodyStream, contentStart - 1, contentLen)
                        If result.Exists(fieldName) Then result.Remove fieldName
                        result.Add fieldName, textDict
                    End If
                End If
            End If
        End If

        pos = nextPos
        ' stop if closing delimiter
        If JaBytesEqual(MidB(bodyBytes, pos, closeLen), closeBytes) Then Exit Do
    Loop

    On Error GoTo 0
    bodyStream.Close
    Set bodyStream = Nothing
    Set JaParseMultipart = result
End Function

Function JaMultipartBoundary(contentType)
    Dim re, m, value
    JaMultipartBoundary = ""
    If CStr(contentType) = "" Then Exit Function
    Set re = New RegExp
    ' No character classes here by design: VBScript RegExp has no POSIX
    ' [:space:] class (the old pattern's [^;[:space:]] never matched a
    ' real boundary -- curl's and every browser's contain letters the
    ' bogus class excludes -- so every upload was refused). Take
    ' everything up to the next parameter separator instead.
    re.Pattern = "boundary=([^;]+)"
    re.IgnoreCase = True
    re.Global = False
    If re.Test(contentType) Then
        Set m = re.Execute(contentType)
        value = Trim(CStr(m(0).SubMatches(0)))
        ' Strip surrounding quotes when the boundary is quoted.
        If Len(value) >= 2 Then
            If Left(value, 1) = """" And Right(value, 1) = """" Then
                value = Mid(value, 2, Len(value) - 2)
            End If
        End If
        JaMultipartBoundary = value
    End If
End Function

Function JaMultipartHeaderParam(headerText, paramName)
    Dim re, m, pattern
    JaMultipartHeaderParam = ""
    pattern = paramName & "=""([^""]*)"""
    Set re = New RegExp
    re.Pattern = pattern
    re.IgnoreCase = True
    re.Global = False
    If re.Test(headerText) Then
        Set m = re.Execute(headerText)
        JaMultipartHeaderParam = CStr(m(0).SubMatches(0))
    End If
End Function

Function JaMultipartFilename(headerText)
    Dim re, m
    JaMultipartFilename = ""
    Set re = New RegExp
    re.Pattern = "filename=""([^""]*)"""
    re.IgnoreCase = True
    re.Global = False
    If re.Test(headerText) Then
        Set m = re.Execute(headerText)
        JaMultipartFilename = CStr(m(0).SubMatches(0))
        ' strip any path component (IE used to send full paths)
        JaMultipartFilename = JaBasename(JaMultipartFilename)
    End If
End Function

Function JaMultipartContentType(headerText)
    Dim re, m
    JaMultipartContentType = ""
    Set re = New RegExp
    re.Pattern = "Content-Type:\s*([^\r\n;]+)"
    re.IgnoreCase = True
    re.Global = False
    If re.Test(headerText) Then
        Set m = re.Execute(headerText)
        JaMultipartContentType = LCase(Trim(CStr(m(0).SubMatches(0))))
    End If
End Function

Function JaBasename(path)
    Dim p
    p = CStr(path)
    p = Replace(p, "/", "\")
    If InStr(p, "\") > 0 Then
        JaBasename = Mid(p, InStrRev(p, "\") + 1)
    Else
        JaBasename = p
    End If
End Function

' A text string as a byte array, for InStrB needles: written through a
' windows-1252 text stream (single-byte charset, so one character is
' one byte) and read back binary. Only the short needles built here
' (delimiter, closing sequence, CRLF) pass through this conversion --
' never the request body.
Function JaTextToBytes(text)
    Dim stm
    Set stm = Server.CreateObject("ADODB.Stream")
    stm.Mode = 3
    stm.Type = 2 ' text
    stm.Open
    stm.Charset = "windows-1252"
    stm.WriteText CStr(text), 0
    stm.Position = 0
    stm.Type = 1 ' binary
    JaTextToBytes = stm.Read
    stm.Close
    Set stm = Nothing
End Function

' Whether two byte strings are byte-identical (vbBinaryCompare via
' StrComp; both sides are the same byte length at every call site).
Function JaBytesEqual(leftBytes, rightBytes)
    JaBytesEqual = False
    On Error Resume Next
    If LenB(leftBytes) <> LenB(rightBytes) Then
        On Error GoTo 0
        Exit Function
    End If
    JaBytesEqual = (StrComp(leftBytes, rightBytes, vbBinaryCompare) = 0)
    If Err.Number <> 0 Then
        Err.Clear
        JaBytesEqual = False
    End If
    On Error GoTo 0
End Function

' The header bytes of one part ([byteOffset, byteOffset+byteLength) of
' the body stream) as text through windows-1252: headers are ASCII, and
' only this small block is ever converted -- the rest of the body is
' searched and sliced in bytes.
Function JaStreamSliceHeaderText(bodyStream, byteOffset, byteLength)
    Dim slice
    JaStreamSliceHeaderText = ""
    On Error Resume Next
    Set slice = Server.CreateObject("ADODB.Stream")
    slice.Mode = 3
    slice.Type = 1 ' binary
    slice.Open
    bodyStream.Position = CLng(byteOffset)
    bodyStream.CopyTo slice, CLng(byteLength)
    slice.Position = 0
    slice.Type = 2 ' text
    slice.Charset = "windows-1252"
    JaStreamSliceHeaderText = slice.ReadText
    If Err.Number <> 0 Then
        Err.Clear
        JaStreamSliceHeaderText = ""
    End If
    slice.Close
    Set slice = Nothing
    On Error GoTo 0
End Function

' The byteLength bytes of bodyStream starting at the 0-based byteOffset,
' copied into a second binary stream and read back: uploaded file
' content is stored byte-exact, never through a text conversion.
Function JaStreamSliceBytes(bodyStream, byteOffset, byteLength)
    Dim slice
    JaStreamSliceBytes = Array()
    On Error Resume Next
    Set slice = Server.CreateObject("ADODB.Stream")
    slice.Mode = 3
    slice.Type = 1 ' binary
    slice.Open
    bodyStream.Position = CLng(byteOffset)
    bodyStream.CopyTo slice, CLng(byteLength)
    slice.Position = 0
    JaStreamSliceBytes = slice.Read
    If Err.Number <> 0 Then
        Err.Clear
        JaStreamSliceBytes = Array()
    End If
    slice.Close
    Set slice = Nothing
    On Error GoTo 0
End Function

' The text-field bytes of bodyStream [byteOffset, byteOffset+byteLength)
' decoded as UTF-8: multipart text fields are UTF-8 by convention, and
' their values are used (folder/type lookups), so they are decoded from
' the binary bytes directly, never through the header conversion.
Function JaStreamSliceText(bodyStream, byteOffset, byteLength)
    Dim slice
    JaStreamSliceText = ""
    On Error Resume Next
    Set slice = Server.CreateObject("ADODB.Stream")
    slice.Mode = 3
    slice.Type = 1 ' binary
    slice.Open
    bodyStream.Position = CLng(byteOffset)
    bodyStream.CopyTo slice, CLng(byteLength)
    slice.Position = 0
    slice.Type = 2 ' text
    slice.Charset = "utf-8"
    JaStreamSliceText = slice.ReadText
    If Err.Number <> 0 Then
        Err.Clear
        JaStreamSliceText = ""
    End If
    slice.Close
    Set slice = Nothing
    On Error GoTo 0
End Function

Function JaBytesLen(bytes)
    On Error Resume Next
    Dim stm
    Set stm = Server.CreateObject("ADODB.Stream")
    stm.Mode = 3
    stm.Type = 1
    stm.Open
    stm.Write bytes
    JaBytesLen = CLng(stm.Size)
    stm.Close
    Set stm = Nothing
    If Err.Number <> 0 Then
        Err.Clear
        JaBytesLen = 0
    End If
    On Error GoTo 0
End Function
%>
