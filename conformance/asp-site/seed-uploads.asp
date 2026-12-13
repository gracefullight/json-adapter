<%@LANGUAGE="VBSCRIPT" CODEPAGE="65001"%>
<%
' Conformance seed-uploads page for the IIS deployment (see
' run-asp-conformance.ps1). Template: __JA_CONN_MAIN__ and
' __JA_STORAGE_ROOT__ are replaced with the run's connection string and
' scratch storage root when the script builds the scratch site. Never deploy
' this page on a real site.
Option Explicit
Response.ContentType = "text/plain"
On Error Resume Next
Dim stm, bodyText, totalBytes
totalBytes = Request.TotalBytes
stm = ""
If totalBytes > 0 Then
    Dim raw, s2
    Set s2 = Server.CreateObject("ADODB.Stream")
    s2.Mode = 3
    s2.Type = 1
    s2.Open
    s2.Write Request.BinaryRead(totalBytes)
    s2.Position = 0
    s2.Type = 2
    s2.Charset = "utf-8"
    bodyText = s2.ReadText
    s2.Close
    Set s2 = Nothing
End If
If Err.Number <> 0 Then
    Response.Status = "500"
    Response.Write "read failed: " & Err.Description
    Response.End
End If
Err.Clear
%>
<!--#include file="inc/ja_json.asp"-->
<!--#include file="inc/ja_http.asp"-->
<%
Dim payload, uploads, files, i, row, conn, cmd
On Error Resume Next
JaAssign payload, JaJsonParse(bodyText)
If Err.Number <> 0 Then
    Response.Status = "500"
    Response.Write "parse failed: " & Err.Description
    Response.End
End If
Err.Clear
uploads = payload("uploads")
files = payload("files")
Set conn = Server.CreateObject("ADODB.Connection")
conn.Open "__JA_CONN_MAIN__"
If Err.Number <> 0 Then
    Response.Status = "500"
    Response.Write "open failed: " & Err.Description
    Response.End
End If
Err.Clear
Dim nowText
nowText = Year(Now()) & "-" & Right("0" & Month(Now()), 2) & "-" & Right("0" & Day(Now()), 2) & " " & Right("0" & Hour(Now()), 2) & ":" & Right("0" & Minute(Now()), 2) & ":" & Right("0" & Second(Now()), 2)
For i = 0 To UBound(uploads)
    JaAssign row, uploads(i)
    Set cmd = Server.CreateObject("ADODB.Command")
    Set cmd.ActiveConnection = conn
    cmd.CommandType = 1
    cmd.CommandText = "INSERT INTO ja_uploads (path, claimed, created_at) VALUES (?, ?, ?)"
    cmd.Parameters.Append cmd.CreateParameter("p", 202, 1, Len(CStr(row("path"))) + 1, CStr(row("path")))
    cmd.Parameters.Append cmd.CreateParameter("c", 3, 1, , CLng(row("claimed")))
    Dim createdAt
    createdAt = nowText
    If row.Exists("created_at") Then createdAt = CStr(row("created_at"))
    cmd.Parameters.Append cmd.CreateParameter("t", 202, 1, Len(createdAt) + 1, createdAt)
    cmd.Execute
    If Err.Number <> 0 Then
        Response.Status = "500"
        Response.Write "insert failed: " & Err.Description
        Response.End
    End If
    Err.Clear
    Set cmd = Nothing
Next
conn.Close
Set conn = Nothing
Dim fso, folderPath, f
Set fso = Server.CreateObject("Scripting.FileSystemObject")
For i = 0 To UBound(files)
    JaAssign row, files(i)
    folderPath = ""
    If CStr(row("folder")) = "images" Then folderPath = "__JA_STORAGE_ROOT__\images"
    If CStr(row("folder")) = "doc" Then folderPath = "__JA_STORAGE_ROOT__\doc"
    Set f = fso.CreateTextFile(folderPath & "\" & CStr(row("name")), True)
    f.Write "seeded"
    f.Close
    Set f = Nothing
Next
Response.Write "seed ok"
%>
