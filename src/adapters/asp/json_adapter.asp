<%@LANGUAGE="VBSCRIPT" CODEPAGE="65001"%>
<%
Option Explicit
Response.CodePage = 65001

' JsonAdapter query endpoint (Classic ASP / VBScript).
' Deploy next to the built JsonAdapter script, with a config.asp beside it
' (copy config.example.asp). Contract: docs/backend-contract.md.
'
' Classic ASP cannot run in GitHub Actions, so this adapter is verified
' only by the static checks (scripts/check-asp.py) and by manual runs
' against the shared conformance suite on a Windows/IIS machine (see
' ../../../conformance/README.md). Test in your IIS environment before
' production use.
%>
<!--#include file="inc/ja_json.asp"-->
<!--#include file="inc/ja_http.asp"-->
<!--#include file="inc/ja_db_filters.asp"-->
<!--#include file="inc/ja_db_exec.asp"-->
<!--#include file="inc/ja_upload_helpers.asp"-->
<!--#include file="inc/ja_query.asp"-->
<!--#include file="inc/ja_db_engine.asp"-->
<!--#include file="config.asp"-->
<%
Dim cfg, method, result, errDetail, versionProblem

On Error Resume Next
Set cfg = JaGetConfig()
If Err.Number <> 0 Then
    errDetail = Err.Description
    Err.Clear
    On Error GoTo 0
    JaSendProblem 500, JaProblemBody(Nothing, 500, "server_error", "Server error", "config load failed: " & errDetail)
    Response.End
End If
On Error GoTo 0

method = CStr(Request.ServerVariables("REQUEST_METHOD"))

' Version gate (B.1): a present X-JA-Version other than 3 is 400 bad_request.
Set versionProblem = JaVersionProblem(cfg)
If Not versionProblem Is Nothing Then
    JaSendProblem 400, versionProblem
    Response.End
End If

JaResolveRequestId cfg
On Error Resume Next
Set result = JaHandleQuery(cfg, method)
If Err.Number <> 0 Then
    errDetail = Err.Description
    Err.Clear
    On Error GoTo 0
    JaLog cfg, "unhandled exception", errDetail
    JaSendProblem 500, JaProblemBody(cfg, 500, "server_error", "Server error", errDetail)
    Response.End
End If
On Error GoTo 0
If CInt(result("status")) >= 400 Then
    JaSendProblem CInt(result("status")), result("body")
ElseIf result.Exists("replayed") Then
    ' Idempotency replay (contract B.2.4).
    JaSendReplay result("body")
Else
    JaSendJson CInt(result("status")), result("body")
End If
%>
