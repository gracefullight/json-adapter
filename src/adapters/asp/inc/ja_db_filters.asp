<%
' Filter building and execution helpers.


Function JaIsAllowedColumn(columnName, allowed)
    Dim i
    JaIsAllowedColumn = False
    If Not IsArray(allowed) Then Exit Function
    For i = 0 To UBound(allowed)
        If CStr(allowed(i)) = CStr(columnName) Then
            JaIsAllowedColumn = True
            Exit Function
        End If
    Next
End Function

Function JaColumnNameValid(columnName)
    Dim re
    Set re = New RegExp
    re.Pattern = "^[A-Za-z_][A-Za-z0-9_.]*$"
    re.Global = False
    JaColumnNameValid = re.Test(CStr(columnName))
End Function


Function JaIsArrayLike(v)
    JaIsArrayLike = False
    If IsArray(v) Then
        JaIsArrayLike = True
    ElseIf JaIsDict(v) Then
        ' numeric-key dict from querystring
        Dim k, allNum
        allNum = True
        For Each k In v.Keys
            If Not JaIsNumericToken(CStr(k)) Then
                allNum = False
                Exit For
            End If
        Next
        JaIsArrayLike = allNum
    End If
End Function

Function JaCollectScalarArray(raw, outDict)
    Dim i, v
    JaCollectScalarArray = False
    If IsArray(raw) Then
        For i = LBound(raw) To UBound(raw)
            JaAssign v, raw(i)
            If Not JaIsScalar(v) Then Exit Function
            outDict.Add CStr(outDict("__count")), v
            outDict("__count") = CInt(outDict("__count")) + 1
        Next
        JaCollectScalarArray = True
        Exit Function
    End If
    If JaIsDict(raw) Then
        Dim maxIdx, k
        maxIdx = -1
        For Each k In raw.Keys
            If JaIsNumericToken(CStr(k)) Then
                If CLng(k) > maxIdx Then maxIdx = CLng(k)
            End If
        Next
        For i = 0 To maxIdx
            If raw.Exists(CStr(i)) Then
                JaAssign v, raw(CStr(i))
            Else
                v = Null
            End If
            If Not JaIsScalar(v) Then Exit Function
            outDict.Add CStr(outDict("__count")), v
            outDict("__count") = CInt(outDict("__count")) + 1
        Next
        JaCollectScalarArray = True
        Exit Function
    End If
End Function




Function JaPlaceholders(n)
    Dim i, s
    s = ""
    For i = 0 To n - 1
        If i > 0 Then s = s & ", "
        s = s & "?"
    Next
    JaPlaceholders = s
End Function

Function JaJoinParts(parts, sep)
    Dim i, s
    s = ""
    For i = 0 To CInt(parts("__count")) - 1
        If i > 0 Then s = s & sep
        s = s & CStr(parts(CStr(i)))
    Next
    JaJoinParts = s
End Function

Function JaIsScalar(v)
    If IsObject(v) Then
        JaIsScalar = False
    ElseIf IsArray(v) Then
        JaIsScalar = False
    Else
        JaIsScalar = True
    End If
End Function

Function JaIsNumericToken(tok)
    Dim re
    Set re = New RegExp
    re.Pattern = "^[0-9]+$"
    re.Global = False
    JaIsNumericToken = re.Test(CStr(tok))
End Function

Function JaIntParam(value, defaultValue)
    If IsEmpty(value) Or IsNull(value) Then
        JaIntParam = defaultValue
        Exit Function
    End If
    If VarType(value) = vbInteger Or VarType(value) = vbLong Or VarType(value) = vbByte Then
        JaIntParam = CLng(value)
        Exit Function
    End If
    If VarType(value) = vbDouble Or VarType(value) = vbSingle Or VarType(value) = vbCurrency Or VarType(value) = vbDecimal Then
        JaIntParam = CLng(value)
        Exit Function
    End If
    Dim s
    s = Trim(CStr(value))
    Dim re
    Set re = New RegExp
    re.Pattern = "^[0-9]+$"
    re.Global = False
    If re.Test(s) Then
        On Error Resume Next
        JaIntParam = CLng(s)
        If Err.Number <> 0 Then
            Err.Clear
            JaIntParam = defaultValue
        End If
        On Error GoTo 0
    Else
        JaIntParam = defaultValue
    End If
End Function

Function JaCountSubstring(s, needle)
    Dim count, pos
    count = 0
    pos = 1
    Do
        pos = InStr(pos, s, needle)
        If pos = 0 Then Exit Do
        count = count + 1
        pos = pos + Len(needle)
    Loop
    JaCountSubstring = count
End Function

Function JaRTrimSemicolon(s)
    Dim out
    out = CStr(s)
    Do While Len(out) > 0
        Dim lastCh
        lastCh = Right(out, 1)
        If lastCh = ";" Or lastCh = " " Or lastCh = vbTab Or lastCh = vbCr Or lastCh = vbLf Then
            out = Left(out, Len(out) - 1)
        Else
            Exit Do
        End If
    Loop
    JaRTrimSemicolon = out
End Function

%>
