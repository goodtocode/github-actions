BeforeAll {
    $script:workflows = @(
        'workload-digitalproduct-app.yml',
        'workload-digitalproduct-iac.yml',
        'platform-shared-ai-iac.yml',
        'platform-shared-mgmt-iac.yml',
        'platform-spoke-iac.yml'
    )
    $script:bash = if ($IsWindows) { Join-Path $env:ProgramFiles 'Git\bin\bash.exe' } else { (Get-Command bash -ErrorAction Stop).Source }

    function Invoke-WorkflowCondition([string]$Expression, [hashtable]$Values) {
        foreach ($environment in @('development', 'production')) {
            $needle = "contains(needs.plan.outputs.matrix, '""environment"":""$environment""')"
            $selected = $Values.Matrix.Contains('"environment":"' + $environment + '"')
            $Expression = $Expression.Replace($needle, $(if ($selected) { '$true' } else { '$false' }))
        }
        foreach ($name in @('needs.plan.outputs.deploy', 'needs.plan.result', 'needs.ci.result', 'needs.development.result', 'github.event_name', 'github.event.inputs.environment')) {
            $Expression = $Expression.Replace($name, "'$($Values[$name])'")
        }
        $Expression = $Expression.Replace('!cancelled()', $(if ($Values.Cancelled) { '$false' } else { '$true' }))
        $Expression = $Expression.Replace('==', '-eq').Replace('&&', '-and').Replace('||', '-or')
        if ($Expression -notmatch "^(?:\s|[()]|-eq|-and|-or|'[a-zA-Z0-9_-]*'|\`$true|\`$false)+$") {
            throw "Unsupported workflow expression: $Expression"
        }
        return [bool](& ([scriptblock]::Create("return ($Expression)")))
    }
}

Describe 'Environment promotion' {
    It 'evaluates the actual plan and job conditions for selected environments and failures' {
        $cases = @(
            @{ Event = 'pull_request'; Environment = ''; RunCd = ''; Dev = $true; Prod = $false },
            @{ Event = 'push'; Environment = ''; RunCd = ''; Dev = $true; Prod = $true },
            @{ Event = 'push'; Environment = ''; RunCd = ''; Dev = $true; Prod = $false; Development = 'failure' },
            @{ Event = 'push'; Environment = ''; RunCd = ''; Dev = $true; Prod = $false; Development = 'cancelled' },
            @{ Event = 'push'; Environment = ''; RunCd = ''; Dev = $false; Prod = $false; Plan = 'failure' },
            @{ Event = 'push'; Environment = ''; RunCd = ''; Dev = $false; Prod = $false; Ci = 'failure'; AppsOnly = $true },
            @{ Event = 'workflow_dispatch'; Environment = 'development'; RunCd = 'true'; Dev = $true; Prod = $false },
            @{ Event = 'workflow_dispatch'; Environment = 'production'; RunCd = 'true'; Dev = $false; Prod = $true },
            @{ Event = 'workflow_dispatch'; Environment = 'all'; RunCd = 'true'; Dev = $true; Prod = $true },
            @{ Event = 'workflow_dispatch'; Environment = 'all'; RunCd = 'true'; Dev = $true; Prod = $false; Development = 'failure' },
            @{ Event = 'workflow_dispatch'; Environment = 'all'; RunCd = 'true'; Dev = $true; Prod = $false; Development = 'skipped' },
            @{ Event = 'workflow_dispatch'; Environment = 'production'; RunCd = 'true'; Dev = $false; Prod = $false; Cancelled = $true },
            @{ Event = 'workflow_dispatch'; Environment = 'all'; RunCd = 'false'; Dev = $true; Prod = $true },
            @{ Event = 'workflow_dispatch'; Environment = 'production'; RunCd = 'false'; Dev = $false; Prod = $true }
        )
        $names = @('EVENT_NAME', 'REF', 'INPUT_ENVIRONMENT', 'INPUT_RUNCD', 'GITHUB_OUTPUT')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
        try {
            foreach ($file in $workflows) {
                $app = $file -eq 'workload-digitalproduct-app.yml'
                $text = Get-Content -Raw -LiteralPath "$PSScriptRoot\..\..\workflows\$file"
                $plan = [regex]::Match($text, '(?s)id: plan\r?\n.*?        run: \|\r?\n(?<body>.*?)\r?\n\r?\n  (?:#|development:)')
                $plan.Success | Should -BeTrue -Because $file
                $script = [regex]::Replace($plan.Groups['body'].Value, '(?m)^ {10}', '')
                $dev = [regex]::Match($text, '(?ms)^  development:\r?\n.*?^    if: \$\{\{ (?<condition>.*?) \}\}')
                $prod = [regex]::Match($text, '(?ms)^  production:\r?\n.*?^    if: \$\{\{ (?<condition>.*?) \}\}')
                $dev.Success | Should -BeTrue -Because $file
                $prod.Success | Should -BeTrue -Because $file
                $text | Should -Match '(?m)^    needs: \[(?:ci, )?plan, development\]\s*$'
                $text | Should -Match '(?m)^    steps: \*deployment_steps\s*$'
                foreach ($case in $cases) {
                    if ($case.AppsOnly -and -not $app) { continue }
                    $output = Join-Path $TestDrive 'promotion-output.txt'
                    if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output }
                    $env:GITHUB_OUTPUT = $output.Replace('\', '/')
                    $env:EVENT_NAME = $case.Event
                    $env:REF = 'refs/heads/main'
                    $env:INPUT_ENVIRONMENT = $case.Environment
                    $env:INPUT_RUNCD = $case.RunCd
                    $script | & $bash
                    $LASTEXITCODE | Should -Be 0
                    $planOutput = @{}
                    foreach ($line in Get-Content -LiteralPath $output) {
                        $parts = $line.Split('=', 2)
                        $planOutput[$parts[0]] = $parts[1]
                    }
                    $values = @{
                        Matrix = $planOutput.matrix
                        'needs.plan.outputs.deploy' = $planOutput.deploy
                        'needs.plan.result' = $(if ($case.Plan) { $case.Plan } else { 'success' })
                        'needs.ci.result' = $(if ($case.Ci) { $case.Ci } else { 'success' })
                        'needs.development.result' = $(if ($case.Development) { $case.Development } elseif ($case.Dev) { 'success' } else { 'skipped' })
                        'github.event_name' = $case.Event
                        'github.event.inputs.environment' = $case.Environment
                        Cancelled = [bool]$case.Cancelled
                    }
                    $development = $values['needs.plan.result'] -eq 'success' -and (-not $app -or $values['needs.ci.result'] -eq 'success') -and -not $values.Cancelled -and (Invoke-WorkflowCondition $dev.Groups['condition'].Value $values)
                    $expectedDev = $case.Dev -and (-not $app -or ($case.Event -ne 'pull_request' -and $case.RunCd -ne 'false'))
                    $development | Should -Be $expectedDev -Because "$file $($case.Event) $($case.Environment)"
                    $expectedProd = $case.Prod -and (-not $app -or ($case.Event -ne 'pull_request' -and $case.RunCd -ne 'false'))
                    (Invoke-WorkflowCondition $prod.Groups['condition'].Value $values) | Should -Be $expectedProd -Because "$file $($case.Event) $($case.Environment) $($case.Development)"
                }
            }
        }
        finally {
            foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
    }
}
