# Weather alert for Suzhou and Taoyuan
$locations = @("Suzhou", "Taoyuan")
foreach ($location in $locations) {
    $url = "http://wttr.in/$location?format=3"
    try {
        $weather = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 10
        Write-Output "$($location): $($weather.Content.Trim())"
    } catch {
        Write-Output "Failed to get weather for $($location): $($_.Exception.Message)"
    }
}