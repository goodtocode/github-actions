BeforeAll {
    $script:workflow = Get-Content -Raw -LiteralPath "$PSScriptRoot\..\..\workflows\platform-shared-edge-staged-iac.yml"
    $script:bash = if ($IsWindows) { Join-Path $env:ProgramFiles 'Git\bin\bash.exe' } else { (Get-Command bash -ErrorAction Stop).Source }
}

Describe 'Static Web App Front Door configuration' {
    It 'adds the instance restriction while preserving existing routing and headers' {
        $path = Join-Path $TestDrive 'staticwebapp.config.json'
        '{"routes":[{"route":"/test"}],"forwardingGateway":{"requiredHeaders":{"X-Existing":"value"}}}' | Set-Content -LiteralPath $path
        & "$PSScriptRoot\..\cd\Set-StaticWebAppFrontDoor.ps1" -ConfigurationPath $path -Enforcement enabled -FrontDoorId '11111111-1111-1111-1111-111111111111' -PublicHostName 'www.example.com'
        $config = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $config.routes[0].route | Should -Be '/test'
        $config.networking.allowedIpRanges | Should -Contain 'AzureFrontDoor.Backend'
        $config.forwardingGateway.requiredHeaders.'X-Existing' | Should -Be 'value'
        $config.forwardingGateway.requiredHeaders.'X-Azure-FDID' | Should -Be '11111111-1111-1111-1111-111111111111'
        $config.forwardingGateway.allowedForwardedHosts | Should -Be @('www.example.com')
    }

    It 'leaves a disabled deployment unchanged and rejects missing or invalid settings' {
        $path = Join-Path $TestDrive 'staticwebapp.config.json'
        '{}' | Set-Content -LiteralPath $path
        & "$PSScriptRoot\..\cd\Set-StaticWebAppFrontDoor.ps1" -ConfigurationPath $path -Enforcement disabled
        { & "$PSScriptRoot\..\cd\Set-StaticWebAppFrontDoor.ps1" -ConfigurationPath $path -Enforcement '' } | Should -Throw '*Enforcement*'
        { & "$PSScriptRoot\..\cd\Set-StaticWebAppFrontDoor.ps1" -ConfigurationPath $path -Enforcement enabled -FrontDoorId invalid -PublicHostName 'www.example.com' } | Should -Throw '*FrontDoorId*'
        { & "$PSScriptRoot\..\cd\Set-StaticWebAppFrontDoor.ps1" -ConfigurationPath $path -Enforcement enabled -FrontDoorId '11111111-1111-1111-1111-111111111111' -PublicHostName 'https://example.com/path' } | Should -Throw '*PublicHostName*'
        (Get-Content -LiteralPath $path -Raw).Trim() | Should -Be '{}'
    }
}

Describe 'Staged edge workflow' {
    It 'requires explicit manual deployment and checks domains, WAF and redirects before publishing' {
        $workflow | Should -Match "github\.event_name == 'workflow_dispatch' && inputs\.runcd"
        $workflow | Should -Match '\[ "\$RUN_CD" = true \] \|\| exit 0'
        $workflow | Should -Match '\$state" = Approved'
        $workflow | Should -Match 'WAF does not protect'
        $workflow | Should -Match '301 https://\$target\$path'
        $workflow | Should -Match 'comm -23'
    }

    It 'contains valid Bash for the Azure CLI action' {
        $match = [regex]::Match($workflow, '(?s)inlineScript: \|\r?\n(?<body>.*)$')
        $match.Success | Should -BeTrue
        $script = [regex]::Replace($match.Groups['body'].Value, '(?m)^ {12}', '')
        $script | & $bash -n
        $LASTEXITCODE | Should -Be 0
    }
}
