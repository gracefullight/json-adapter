<%@LANGUAGE="VBSCRIPT" CODEPAGE="65001"%>
<%
' Conformance reset page for the IIS deployment (see run-asp-conformance.ps1).
' Template: __JA_SCHEMA_PATH__, __JA_CONN_MAIN__ and __JA_CONN_OTHER__ are
' replaced with the run's schema file and connection strings when the script
' builds the scratch site; __JA_STORAGE_ROOT__ is replaced with the scratch
' storage root whose images/ and doc/ folders are cleared below. Never deploy
' this page on a real site.
Option Explicit
Response.ContentType = "text/plain"
On Error Resume Next

Sub ResetDb(connStr, schemaPath)
    Dim conn, fso, f, sql, lines, i, stmt, ln
    Set conn = Server.CreateObject("ADODB.Connection")
    conn.Open connStr
    If Err.Number <> 0 Then
        Response.Status = "500"
        Response.Write "open failed: " & Err.Description
        Response.End
    End If
    Err.Clear
    Set fso = Server.CreateObject("Scripting.FileSystemObject")
    Set f = fso.OpenTextFile(schemaPath, 1)
    sql = f.ReadAll
    f.Close
    Set fso = Nothing
    sql = Replace(sql, vbCr, "")
    lines = Split(sql, vbLf)
    stmt = ""
    For i = 0 To UBound(lines)
        ln = Trim(lines(i))
        If Left(ln, 2) = "--" Then
        ElseIf ln <> "" Then
            If stmt <> "" Then stmt = stmt & " "
            stmt = stmt & ln
            If Right(stmt, 1) = ";" Then
                conn.Execute Left(stmt, Len(stmt) - 1)
                If Err.Number <> 0 Then
                    Response.Status = "500"
                    Response.Write "exec failed [" & Left(stmt, 100) & "]: " & Err.Description
                    conn.Close
                    Response.End
                End If
                Err.Clear
                stmt = ""
            End If
        End If
    Next
    If Trim(stmt) <> "" Then
        conn.Execute stmt
        If Err.Number <> 0 Then
            Response.Status = "500"
            Response.Write "exec failed [" & Left(stmt, 100) & "]: " & Err.Description
            conn.Close
            Response.End
        End If
        Err.Clear
    End If
    conn.Close
    Set conn = Nothing
    Err.Clear
    On Error GoTo 0
    On Error Resume Next
End Sub

Sub ClearFolder(fso, folderPath)
    Dim folder, file
    If fso.FolderExists(folderPath) Then
        Set folder = fso.GetFolder(folderPath)
        For Each file In folder.Files
            fso.DeleteFile file.Path, True
        Next
    End If
End Sub

Dim schemaPath, fso2
Application("ja_uploads_last_sweep") = Empty
schemaPath = "__JA_SCHEMA_PATH__"
ResetDb "__JA_CONN_MAIN__", schemaPath
ResetDb "__JA_CONN_OTHER__", schemaPath
Set fso2 = Server.CreateObject("Scripting.FileSystemObject")
ClearFolder fso2, "__JA_STORAGE_ROOT__\images"
ClearFolder fso2, "__JA_STORAGE_ROOT__\doc"
Response.Write "reset ok"
%>
