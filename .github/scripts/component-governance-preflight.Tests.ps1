$preflightPath = Join-Path $PSScriptRoot "component-governance-preflight.ps1"

Describe "Component Governance preflight authentication" {
    BeforeEach {
        $savedEnvironment = @{}
        foreach ($name in @("ADO_GOVERNANCE_BEARER_TOKEN", "ADO_MCP_PAT_B64", "GITHUB_ENV")) {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
            [Environment]::SetEnvironmentVariable($name, $null, "Process")
        }
        $env:GITHUB_ENV = Join-Path $TestDrive "workflow-env"
        $outputPath = Join-Path $TestDrive "alerts.json"

        function az {
            param(
                [Parameter(ValueFromRemainingArguments = $true)]
                [string[]]$Arguments
            )
        }
        Mock az {
            $global:LASTEXITCODE = 0
            "test-cli-token"
        }
        Mock Get-Command { [pscustomobject]@{ Name = "az" } } -ParameterFilter { $Name -eq "az" }
        Mock Invoke-RestMethod {
            [pscustomobject]@{
                id = "test-repository"
                name = "API-ImmersiveReader-Public-SDK-Deployment"
            }
        }
        Mock Invoke-WebRequest {
            if ($Uri -like "*SnapshotTypes*") {
                return @{
                    Content = '{"value":[{"typeId":42,"buildType":"/247975/production","externalTrackingState":"production","latestScanDate":"2026-01-01T00:00:00Z"}]}'
                    Headers = @{}
                }
            }
            return @{ Content = '{"value":[]}'; Headers = @{} }
        }
    }

    AfterEach {
        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], "Process")
        }
    }

    It "uses the signed-in CLI only when explicitly enabled" {
        & $preflightPath -OutputPath $outputPath -UseAzureCliAuthentication

        Assert-MockCalled az -Times 1 -Exactly -Scope It -ParameterFilter {
            ($Arguments -join " ") -eq "account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken --output tsv --only-show-errors"
        }
        Assert-MockCalled Invoke-RestMethod -Times 1 -Exactly -Scope It -ParameterFilter {
            $Headers.Authorization -eq "Bearer test-cli-token"
        }
        $payload = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
        $payload.snapshot.typeId | Should Be 42
        $payload.activeSecurityAlertCount | Should Be 0
    }

    It "prefers a configured bearer token over CLI and PAT authentication" {
        $env:ADO_GOVERNANCE_BEARER_TOKEN = "test-bearer"
        $env:ADO_MCP_PAT_B64 = "test-pat"

        & $preflightPath -OutputPath $outputPath -UseAzureCliAuthentication

        Assert-MockCalled az -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-RestMethod -Times 1 -Exactly -Scope It -ParameterFilter {
            $Headers.Authorization -eq "Bearer test-bearer"
        }
    }

    It "preserves PAT authentication" {
        $env:ADO_MCP_PAT_B64 = "test-pat"

        & $preflightPath -OutputPath $outputPath -UseAzureCliAuthentication

        Assert-MockCalled az -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-RestMethod -Times 1 -Exactly -Scope It -ParameterFilter {
            $Headers.Authorization -eq "Basic test-pat"
        }
    }

    It "fails without credentials rather than silently using the CLI" {
        { & $preflightPath -OutputPath $outputPath } | Should Throw "-UseAzureCliAuthentication"

        Assert-MockCalled az -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-RestMethod -Times 0 -Exactly -Scope It
        Get-Content -LiteralPath $env:GITHUB_ENV -Raw | Should Match "CG_LIVE_ALERTS_STATUS=unavailable"
    }

    It "fails clearly when CLI authentication is requested but CLI is missing" {
        Mock Get-Command { $null } -ParameterFilter { $Name -eq "az" }

        { & $preflightPath -OutputPath $outputPath -UseAzureCliAuthentication } | Should Throw "Azure CLI is not installed"

        Assert-MockCalled Invoke-RestMethod -Times 0 -Exactly -Scope It
    }

    It "rejects a failed token request and removes a stale payload" {
        Mock az {
            $global:LASTEXITCODE = 1
            "unusable-token"
        }
        Set-Content -LiteralPath $outputPath -Value "stale"

        { & $preflightPath -OutputPath $outputPath -UseAzureCliAuthentication } | Should Throw "Run az login"

        Test-Path -LiteralPath $outputPath | Should Be $false
        Assert-MockCalled Invoke-RestMethod -Times 0 -Exactly -Scope It
    }

    It "rejects an empty CLI token even if CLI reports success" {
        Mock az { $global:LASTEXITCODE = 0 }

        { & $preflightPath -OutputPath $outputPath -UseAzureCliAuthentication } | Should Throw "Run az login"

        Assert-MockCalled Invoke-RestMethod -Times 0 -Exactly -Scope It
    }
}
