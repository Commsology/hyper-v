' Generic Script cluster resource: runs Invoke-RouteFailover.ps1 when its group comes online.
' Design: a failure to move routes is logged and never fails the resource, so a VPC API or
' metadata service outage cannot take the cluster name or the Network Controller offline.
' IsAlive runs the same check again in the background, so a failed run is retried without a failover.

Const ScriptDir = "C:\ProgramData\hv-route-failover"

Function Command(resourceName)
    Command = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & ScriptDir & "\Invoke-RouteFailover.ps1"" -ResourceName """ & resourceName & """"
End Function

Function Open()
    Open = True
End Function

Function Online()
    Dim shell, exitCode
    Set shell = CreateObject("WScript.Shell")
    exitCode = shell.Run(Command(Resource.Name), 0, True)
    If exitCode <> 0 Then
        Resource.LogInformation "Route update reported a failure (exit " & exitCode & "). See " & ScriptDir & "\route-failover.log."
    End If
    Online = True
End Function

Function LooksAlive()
    LooksAlive = True
End Function

Function IsAlive()
    Dim shell
    Set shell = CreateObject("WScript.Shell")
    shell.Run Command(Resource.Name), 0, False
    IsAlive = True
End Function

Function Offline()
    Offline = True
End Function

Function Close()
    Close = True
End Function

Function Terminate()
    Terminate = True
End Function
