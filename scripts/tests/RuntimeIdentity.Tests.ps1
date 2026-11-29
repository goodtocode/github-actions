BeforeAll {
    $workflow = Get-Content -Raw (Join-Path $PSScriptRoot '..\..\workflows\workload-digitalproduct-app.yml')
    $script:steps = @{}
    foreach ($component in @('API', 'WEB')) {
        $marker = '      - name: ${{ env.AZURE_' + $component + 'APP_NAME }} app settings'
        $start = $workflow.IndexOf($marker)
        if ($start -lt 0) { throw "Missing $component app settings step." }
        $end = $workflow.IndexOf('      - name: ', $start + $marker.Length)
        $section = $workflow.Substring($start, $end - $start)
        $match = [regex]::Match($section, '(?ms)^        run: \|\r?\n(?<body>.*?)^        shell: pwsh')
        if (-not $match.Success) { throw "Missing $component app settings script." }
        $script:steps[$component] = @{
            Section = $section
            Script = [scriptblock]::Create(($match.Groups['body'].Value -replace '(?m)^ {10}', ''))
        }
    }
}

Describe 'Runtime identity app settings' {
    BeforeEach {
        $script:saved = @{}
        foreach ($name in @('APPLICATION_INSIGHTS_RESOURCE_ID', 'AZURE_RG_NAME', 'AZURE_APIAPP_NAME',
                'AZURE_WEBAPP_NAME', 'RUNTIME_ENV', 'EEID_INSTANCE', 'EEID_TENANT_ID', 'API_CLIENT_ID',
                'WEB_CLIENT_ID', 'EEID_VALIDATE_AUTHORITY', 'AZURE_OPENAI_ENDPOINT', 'AZURE_OPENAI_APIKEY',
                'RUNTIME_AUTHENTICATION', 'API_DELEGATED_DOWNSTREAM', 'API_CLIENT_SECRET',
                'WEB_CLIENT_SECRET', 'API_MANAGED_IDENTITY_CLIENT_ID', 'WEB_MANAGED_IDENTITY_CLIENT_ID',
                'HAS_API', 'API_BASE_URL', 'BACKEND_API_BASE_URL')) {
            $script:saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }
        $env:APPLICATION_INSIGHTS_RESOURCE_ID = 'insights'
        $env:AZURE_RG_NAME = 'rg'
        $env:AZURE_APIAPP_NAME = 'api'
        $env:AZURE_WEBAPP_NAME = 'web'
        $env:HAS_API = 'true'
        $env:API_BASE_URL = 'https://api.example.test'
        $env:API_MANAGED_IDENTITY_CLIENT_ID = '11111111-1111-1111-1111-111111111111'
        $env:WEB_MANAGED_IDENTITY_CLIENT_ID = '22222222-2222-2222-2222-222222222222'
        $env:API_CLIENT_SECRET = 'synthetic-api-secret'
        $env:WEB_CLIENT_SECRET = 'synthetic-web-secret'
        $env:API_DELEGATED_DOWNSTREAM = 'true'
        $global:RuntimeArguments = @()
        Mock az {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'resource') {
                return '{"instrumentationKey":"synthetic-key","connectionString":"synthetic-connection"}'
            }
            $global:RuntimeArguments = @($args)
        }
    }

    AfterEach {
        foreach ($name in $script:saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $script:saved[$name], 'Process')
        }
        Remove-Variable RuntimeArguments -Scope Global
    }

    It 'sets the selected credential without sending the other credential' -ForEach @(
        @{ Component = 'API'; Mode = 'ManagedIdentity'; Identity = '11111111-1111-1111-1111-111111111111'; Secret = 'synthetic-api-secret' }
        @{ Component = 'WEB'; Mode = 'ManagedIdentity'; Identity = '22222222-2222-2222-2222-222222222222'; Secret = 'synthetic-web-secret' }
        @{ Component = 'API'; Mode = 'ClientSecret'; Identity = '11111111-1111-1111-1111-111111111111'; Secret = 'synthetic-api-secret' }
        @{ Component = 'WEB'; Mode = 'ClientSecret'; Identity = '22222222-2222-2222-2222-222222222222'; Secret = 'synthetic-web-secret' }
    ) {
        $script:steps[$Component].Section | Should -Match 'RUNTIME_AUTHENTICATION:'
        if ($Component -eq 'API') { $script:steps[$Component].Section | Should -Match 'API_DELEGATED_DOWNSTREAM:' }
        $env:RUNTIME_AUTHENTICATION = $Mode
        & $script:steps[$Component].Script
        $global:RuntimeArguments | Should -Contain "EntraExternalId:Authentication=$Mode"
        if ($Mode -eq 'ManagedIdentity') {
            $global:RuntimeArguments | Should -Contain "EntraExternalId:ClientCredentials:0:ManagedIdentityClientId=$Identity"
            $global:RuntimeArguments | Should -Not -Contain "EntraExternalId:ClientSecret=$Secret"
        }
        else {
            $global:RuntimeArguments | Should -Contain "EntraExternalId:ClientSecret=$Secret"
            $global:RuntimeArguments | Should -Not -Contain "EntraExternalId:ClientCredentials:0:ManagedIdentityClientId=$Identity"
        }
    }

    It 'does not configure API client credentials when no downstream call is selected' {
        $env:RUNTIME_AUTHENTICATION = 'ManagedIdentity'
        $env:API_DELEGATED_DOWNSTREAM = 'false'
        & $script:steps.API.Script
        @($global:RuntimeArguments | Where-Object { $_ -like 'EntraExternalId:ClientCredentials:*' }).Count | Should -Be 0
    }

    It 'fails before changing settings when the selected identity is missing' {
        $env:RUNTIME_AUTHENTICATION = 'ManagedIdentity'
        $env:WEB_MANAGED_IDENTITY_CLIENT_ID = ''
        { & $script:steps.WEB.Script } | Should -Throw '*user-assigned managed identity is required*'
        $global:RuntimeArguments.Count | Should -Be 0
    }
}
