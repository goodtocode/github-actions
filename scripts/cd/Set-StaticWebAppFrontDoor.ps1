[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ConfigurationPath,
    [Parameter(Mandatory)][AllowEmptyString()][string]$Enforcement,
    [AllowEmptyString()][string]$FrontDoorId,
    [AllowEmptyString()][string]$PublicHostName
)

$ErrorActionPreference = 'Stop'
if ($Enforcement -notin @('enabled', 'disabled')) {
    throw 'Enforcement must be enabled or disabled.'
}
if ($Enforcement -eq 'disabled') { return }

$id = [guid]::Empty
if (-not [guid]::TryParse($FrontDoorId, [ref]$id) -or $id -eq [guid]::Empty) {
    throw 'FrontDoorId must identify the intended Front Door profile.'
}
if ([uri]::CheckHostName($PublicHostName) -ne [System.UriHostNameType]::Dns) {
    throw 'PublicHostName must be a DNS hostname without a scheme, port, or path.'
}

$config = Get-Content -LiteralPath $ConfigurationPath -Raw | ConvertFrom-Json -AsHashtable
if ($config -isnot [System.Collections.IDictionary]) {
    throw 'Static Web App configuration must be a JSON object.'
}
if (-not $config.networking) { $config.networking = @{} }
if (-not $config.forwardingGateway) { $config.forwardingGateway = @{} }
if (-not $config.forwardingGateway.requiredHeaders) { $config.forwardingGateway.requiredHeaders = @{} }
$config.networking.allowedIpRanges = @('AzureFrontDoor.Backend')
$config.forwardingGateway.requiredHeaders['X-Azure-FDID'] = $id.ToString()
$config.forwardingGateway.allowedForwardedHosts = @($PublicHostName)
$config | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $ConfigurationPath -Encoding utf8
