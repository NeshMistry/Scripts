 

#If you get a permissions error, the following command may help 
#Set-ExecutionPolicy -ExecutionPolicy unrestricted -Scope CurrentUser 
# -- FILL IN THESE VARIABLES -- 
$tenanthostname = ".secretservercloud.com" 
$region = "ca"                                                                      #possible values: us | eu | ca | sea | au | uk 
$sbtransporttype = "websockets"                                                     #possible values: websockets | amqp 
$customersb = ".servicebus.windows.net"      #get from https://<YOURTENANT>.delinea.app/view/vault/diagnostics/system/service-bus page 
# ----------------------------- 
#web server 
Test-NetConnection -ComputerName $tenanthostname -Port 443 | ft ComputerName,RemotePort,TcpTestSucceeded 
#DE Response Service Bus Primary 
Test-NetConnection -ComputerName thycotic-ssc-$region-er-sb-01-prod-b.servicebus.windows.net -Port 443 | ft ComputerName,RemotePort,TcpTestSucceeded 
if ($sbtransporttype -eq "amqp") { 
    Test-NetConnection -ComputerName thycotic-ssc-$region-er-sb-01-prod-b.servicebus.windows.net -Port 5671 | ft ComputerName,RemotePort,TcpTestSucceeded 
    Test-NetConnection -ComputerName thycotic-ssc-$region-er-sb-01-prod-b.servicebus.windows.net -Port 5672 | ft ComputerName,RemotePort,TcpTestSucceeded 
} 
#DE Response Service Bus DR 
Test-NetConnection -ComputerName thycotic-ssc-$region-er-sb-02-prod-b.servicebus.windows.net -Port 443 | ft ComputerName,RemotePort,TcpTestSucceeded 
if ($sbtransporttype -eq "amqp") { 
    Test-NetConnection -ComputerName thycotic-ssc-$region-er-sb-02-prod-b.servicebus.windows.net -Port 5671 | ft ComputerName,RemotePort,TcpTestSucceeded 
    Test-NetConnection -ComputerName thycotic-ssc-$region-er-sb-02-prod-b.servicebus.windows.net -Port 5672 | ft ComputerName,RemotePort,TcpTestSucceeded 
} 
#Customer Service Bus 
Test-NetConnection -ComputerName $customersb -Port 443 | ft ComputerName,RemotePort,TcpTestSucceeded 
if ($sbtransporttype -eq "amqp") { 
    Test-NetConnection -ComputerName $customersb -Port 5671 | ft ComputerName,RemotePort,TcpTestSucceeded 
    Test-NetConnection -ComputerName $customersb -Port 5672 | ft ComputerName,RemotePort,TcpTestSucceeded 
} 