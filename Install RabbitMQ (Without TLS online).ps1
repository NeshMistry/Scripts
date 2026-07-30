# Get the values from your Secret Server Site Connector page for the following:
$username = "q4kuhK6JSqxmBqv0cPC0lhvcYYgoDxG8DivTIJ55AnC56YLSL4QZ42BUrOREoxDP"
$password = "jSPEeEi5NTYHL2y69TD58va1CZ5qC_m2AFgs4Ou1OBCYdoxP0xRZHaUlM9ma_mZU"

# Create a PSCredential object to use for the installation  
$credential = New-Object System.Management.Automation.PSCredential ($username, (ConvertTo-SecureString -String $password -AsPlainText -Force))

# Insert RabbitMQ Admin User Credentials 
$adminUsername = "admin"  
$adminPassword = "Langdale1990#"

# Create a PSCredential object to use for the installation
$adminCredential = New-Object System.Management.Automation.PSCredential ($adminUsername, (ConvertTo-SecureString -String $adminPassword -AsPlainText -Force))

#Online install without TLS command  
Install-Connector `
    -Credential $credential `
    -AdminCredential $adminCredential `
      -InstallPath "C:\Program Files\RabbitMQ" `
    -Verbose;