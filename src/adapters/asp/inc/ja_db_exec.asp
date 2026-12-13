<%
' ADO execution helpers (Command + Parameters only).


' True when the open ADO connection talks to SQL Server. Detection needs no
' new setting and must stay narrow: appending T-SQL to a write on any other
' database fails the whole write (Oracle 12c+, PostgreSQL and DB2 also
' accept OFFSET ... FETCH, so paging.dialect says nothing about the DBMS).
' First choice is the connection's DBMS name ("Microsoft SQL Server" for
' OLE DB providers and for ODBC through MSDASQL). Only when that property
' cannot be read do we fall back to the Provider value and the Driver=
' value of the connection string -- never a substring search over the
' whole connection string, where a database name or password could match.
' When neither says SQL Server the legacy path runs unchanged.
Function JaIsSqlServerConnection(conn, config)
    Dim dbmsName, provider, driverValue
    JaIsSqlServerConnection = False
    dbmsName = ""
    On Error Resume Next
    dbmsName = LCase(CStr(conn.Properties("DBMS Name").Value))
    If Err.Number = 0 Then
        If InStr(dbmsName, "microsoft sql server") > 0 Then
            JaIsSqlServerConnection = True
        End If
        On Error GoTo 0
        Exit Function
    End If
    Err.Clear
    On Error GoTo 0

    provider = ""
    On Error Resume Next
    provider = LCase(CStr(conn.Provider))
    Err.Clear
    On Error GoTo 0
    If JaIsSqlServerProvider(provider) Then
        JaIsSqlServerConnection = True
        Exit Function
    End If

    driverValue = ""
    On Error Resume Next
    driverValue = JaConnStringValue(CStr(conn.ConnectionString), "driver")
    Err.Clear
    On Error GoTo 0
    If JaIsSqlServerProvider(driverValue) Then
        JaIsSqlServerConnection = True
        Exit Function
    End If
End Function

' The follow-up statement that reads the just-inserted identity on a
' NON-SQL-Server connection (SQL Server uses the same-batch
' SCOPE_IDENTITY() instead). SQLite has no @@IDENTITY -- the statement is
' a syntax error there, so every write silently lost its insert id --
' its connection-scoped equivalent is last_insert_rowid(). Detection is
' the same narrow DBMS Name read JaIsSqlServerConnection uses (no new
' setting, no connection-string substring search): only a DBMS Name
' naming SQLite switches the statement; every other database keeps the
' pre-existing @@IDENTITY follow-up exactly as before.
Function JaInsertIdSql(conn)
    Dim dbmsName
    JaInsertIdSql = "SELECT @@IDENTITY AS insert_id"
    dbmsName = ""
    On Error Resume Next
    dbmsName = LCase(CStr(conn.Properties("DBMS Name").Value))
    If Err.Number <> 0 Then
        Err.Clear
        On Error GoTo 0
        Exit Function
    End If
    On Error GoTo 0
    If InStr(dbmsName, "sqlite") > 0 Then
        JaInsertIdSql = "SELECT last_insert_rowid() AS insert_id"
    End If
End Function

' Deliberately exact needles for a Provider or Driver= value only (the
' caller passes a single value, never the whole connection string).
Function JaIsSqlServerProvider(value)
    Dim probe
    JaIsSqlServerProvider = False
    probe = LCase(Trim(CStr(value)))
    If probe = "sqloledb" Then JaIsSqlServerProvider = True
    If probe = "sqloledb.1" Then JaIsSqlServerProvider = True
    If probe = "msoledbsql" Then JaIsSqlServerProvider = True
    If InStr(probe, "msoledbsql.") = 1 Then JaIsSqlServerProvider = True
    If probe = "sqlncli" Then JaIsSqlServerProvider = True
    If InStr(probe, "sqlncli") = 1 Then JaIsSqlServerProvider = True
    If probe = "sqlsrv32.dll" Then JaIsSqlServerProvider = True
    If probe = "sql server" Then JaIsSqlServerProvider = True
    If InStr(probe, "sql server") = 1 Then JaIsSqlServerProvider = True
    If InStr(probe, "sqlsrv") = 1 Then JaIsSqlServerProvider = True
    If InStr(probe, "sqlclient") = 1 Then JaIsSqlServerProvider = True
    If InStr(probe, "microsoft.sqlserver") = 1 Then JaIsSqlServerProvider = True
End Function

' Reads one key's value out of an ADO connection string ("Driver={...};..."
' or "Driver=...;..."), case-insensitively by key. Only the named key's
' value is returned -- callers must not substring-search other keys
' (database names, passwords, ...).
Function JaConnStringValue(connStr, key)
    Dim rest, eqPos, semiPos, k, v
    JaConnStringValue = ""
    rest = CStr(connStr)
    Do While Len(rest) > 0
        eqPos = InStr(rest, "=")
        If eqPos = 0 Then Exit Do
        k = Trim(Left(rest, eqPos - 1))
        rest = Mid(rest, eqPos + 1)
        If Left(rest, 1) = "{" Then
            semiPos = InStr(rest, "};")
            If semiPos = 0 Then
                v = rest
                rest = ""
            Else
                v = Left(rest, semiPos)
                rest = Mid(rest, semiPos + 2)
            End If
        Else
            semiPos = InStr(rest, ";")
            If semiPos = 0 Then
                v = rest
                rest = ""
            Else
                v = Left(rest, semiPos - 1)
                rest = Mid(rest, semiPos + 1)
            End If
        End If
        If LCase(k) = LCase(CStr(key)) Then
            JaConnStringValue = Trim(v)
            Exit Function
        End If
    Loop
End Function

' Walks the recordsets of a multi-statement batch and returns the first
' "insert_id" column value found (Null when the batch produced none).
' SCOPE_IDENTITY() is appended to the write itself, so it comes back as a
' recordset of the same batch/scope. Closed recordsets are skipped, never
' treated as the end: for "INSERT ...; SELECT ..." ADO returns the INSERT's
' row-count result first as a CLOSED recordset (State 0) and the SELECT as
' the next recordset; with NOCOUNT ON the SELECT can come first instead.
' We only read fields on an open recordset and always advance with
' NextRecordset, stopping when it returns Nothing or raises.
Function JaFindInsertId(rs)
    Dim i, dummy
    JaFindInsertId = Null
    On Error Resume Next
    Do While Not rs Is Nothing
        If rs.State <> 0 Then
            If Not rs.EOF Then
                For i = 0 To rs.Fields.Count - 1
                    If LCase(CStr(rs.Fields(i).Name)) = "insert_id" Then
                        JaFindInsertId = rs.Fields(i).Value
                        Err.Clear
                        On Error GoTo 0
                        Exit Function
                    End If
                Next
            End If
        End If
        Err.Clear
        Set rs = rs.NextRecordset(dummy)
        If Err.Number <> 0 Then
            Err.Clear
            Exit Do
        End If
    Loop
    On Error GoTo 0
End Function

' Records-affected for a write. Drivers executing a multi-statement batch
' with a trailing SELECT may report no usable count (-1/empty); an insert
' that produced an identity affected at least the inserted row.
Function JaAffectedValue(affected, insertIdVal, isSqlServer)
    Dim n
    JaAffectedValue = 0
    On Error Resume Next
    n = CLng(affected)
    If Err.Number <> 0 Then
        Err.Clear
        n = -2
    End If
    On Error GoTo 0
    If n >= 0 Then
        JaAffectedValue = n
        Exit Function
    End If
    If isSqlServer Then
        If Not IsNull(insertIdVal) And Not IsEmpty(insertIdVal) Then
            If CStr(insertIdVal) <> "" And CStr(insertIdVal) <> "0" Then
                JaAffectedValue = 1
            End If
        End If
    End If
End Function




Function JaCreateParam(cmd, name, value)
    Dim p, vType, s
    If IsNull(value) Or IsEmpty(value) Then
        ' adVarWChar (202), size 1, Null
        Set p = cmd.CreateParameter(name, 202, 1, 1, Null)
        Set JaCreateParam = p
        Exit Function
    End If

    vType = VarType(value)
    Select Case vType
        Case vbInteger, vbLong, vbByte
            Set p = cmd.CreateParameter(name, 3, 1, , CLng(value)) ' adInteger
        Case vbSingle, vbDouble, vbCurrency, vbDecimal
            Set p = cmd.CreateParameter(name, 5, 1, , CDbl(value)) ' adDouble
        Case vbBoolean
            Set p = cmd.CreateParameter(name, 11, 1, , CBool(value)) ' adBoolean
        Case vbDate
            Set p = cmd.CreateParameter(name, 7, 1, , CDate(value)) ' adDate
        Case Else
            s = CStr(value)
            Set p = cmd.CreateParameter(name, 202, 1, Len(s) + 1, s) ' adVarWChar
    End Select
    Set JaCreateParam = p
End Function

Function JaRecordsetToArray(rs)
    Dim rows(), rowCount, i, dict, fld, val
    rowCount = 0
    Do While Not rs.EOF
        ReDim Preserve rows(rowCount)
        Set dict = Server.CreateObject("Scripting.Dictionary")
        For i = 0 To rs.Fields.Count - 1
            Set fld = rs.Fields(i)
            JaAssign val, fld.Value
            If IsNull(val) Or IsEmpty(val) Then
                dict.Add CStr(fld.Name), Null
            Else
                dict.Add CStr(fld.Name), val
            End If
        Next
        Set rows(rowCount) = dict
        rowCount = rowCount + 1
        rs.MoveNext
    Loop
    If rowCount = 0 Then
        JaRecordsetToArray = Array()
    Else
        JaRecordsetToArray = rows
    End If
End Function

' The capped variant of JaRecordsetToArray for an unpaged read (contract
' B.6): reads rows until cap + 1 have been seen and NEVER past the extra
' one -- the SQL is not rewritten, the statement is simply released.
' Returns { rows, over } where rows is the same array shape
' JaRecordsetToArray returns (Array() when empty) and over (a Dictionary,
' Nothing when the cap held) testifies the extra row existed, so the
' caller can answer 400 too_many_rows and close the recordset it
' abandons. cap is a Long read with CLng by the caller (0 or negative
' means no cap: every row is read, exactly as JaRecordsetToArray does).
' Each field is read ONCE into a local (through MSDASQL a long field's
' Value can be read only once per row), and an early abandon leaves the
' recordset open for the caller to Close.
Function JaRecordsetToArrayCapped(rs, cap)
    Dim res, rows(), rowCount, i, dict, fld, val, capValue
    Set res = Server.CreateObject("Scripting.Dictionary")
    res.Add "over", Nothing
    rowCount = 0
    capValue = CLng(cap)
    Do While Not rs.EOF
        If capValue > 0 Then
            If rowCount >= capValue Then
                ' The extra row exists: stop here, never reading its
                ' fields or advancing the recordset any further.
                Set res("over") = Server.CreateObject("Scripting.Dictionary")
                res("over").Add "cap", capValue
                Exit Do
            End If
        End If
        ReDim Preserve rows(rowCount)
        Set dict = Server.CreateObject("Scripting.Dictionary")
        For i = 0 To rs.Fields.Count - 1
            Set fld = rs.Fields(i)
            JaAssign val, fld.Value
            If IsNull(val) Or IsEmpty(val) Then
                dict.Add CStr(fld.Name), Null
            Else
                dict.Add CStr(fld.Name), val
            End If
        Next
        Set rows(rowCount) = dict
        rowCount = rowCount + 1
        rs.MoveNext
    Loop
    If rowCount = 0 Then
        res.Add "rows", Array()
    Else
        res.Add "rows", rows
    End If
    Set JaRecordsetToArrayCapped = res
End Function
%>
