param(
  [string]$Email = $(if ($env:K6_EMAIL) { $env:K6_EMAIL } else { "admin@smart-ppe.local" }),
  [string]$Password = $env:K6_PASSWORD,
  [switch]$SkipCleanup
)

$ErrorActionPreference = "Stop"

$InfraDir = Split-Path -Parent $PSScriptRoot
$EnvFile = Join-Path $InfraDir ".env"
$ResultsDir = Join-Path $PSScriptRoot "results"
New-Item -ItemType Directory -Force -Path $ResultsDir | Out-Null

# Load ONLY needed internal tokens from .env without printing secret values
$EnvVars = @{}
if (Test-Path $EnvFile) {
  Get-Content $EnvFile | ForEach-Object {
    if ($_ -match '^\s*([^#=\s]+)\s*=\s*(.*)\s*$') {
      $k = $matches[1]
      $v = $matches[2].Trim('"').Trim("'")
      $EnvVars[$k] = $v
    }
  }
}

$GatewaySecret = if ($env:GATEWAY_INTERNAL_SECRET) { $env:GATEWAY_INTERNAL_SECRET } else { $EnvVars["GATEWAY_INTERNAL_SECRET"] }
$InternalToken = if ($env:INTERNAL_SERVICE_TOKEN) { $env:INTERNAL_SERVICE_TOKEN } else { $EnvVars["INTERNAL_SERVICE_TOKEN"] }
$PgUser = if ($env:PPE_POSTGRES_USER) { $env:PPE_POSTGRES_USER } elseif ($EnvVars["PPE_POSTGRES_USER"]) { $EnvVars["PPE_POSTGRES_USER"] } else { "postgres" }

if (-not $Password) {
  Write-Error "Provide K6_PASSWORD env var or -Password parameter (never hardcode secrets in scripts)."
  exit 1
}

$RunId = (Get-Date -Format "yyyyMMddHHmmss")
$K6Scripts = @(
  @{ Name = "01-read-jwks-auth"; File = "01-read-jwks-auth.js" },
  @{ Name = "02-ai-ingestion-dedup"; File = "02-ai-ingestion-dedup.js" },
  @{ Name = "03-mixed-stress"; File = "03-mixed-stress.js" }
)

Write-Host "[k6] Running benchmark suite (runId=$RunId) on Docker network ppe_infra_net..."

$MountPath = ($PSScriptRoot + "\k6") -replace '\\', '/'
$ResultsMount = $ResultsDir -replace '\\', '/'

foreach ($s in $K6Scripts) {
  Write-Host "[k6] === Scenario: $($s.Name) ==="
  $summaryFile = "/results/$($s.Name).json"
  docker run --rm `
    --network ppe_infra_net `
    -v "${MountPath}:/scripts:ro" `
    -v "${ResultsMount}:/results" `
    -e "GATEWAY_URL=http://traefik:80" `
    -e "INCIDENT_INTERNAL_URL=http://incident-service:8893" `
    -e "K6_EMAIL=$Email" `
    -e "K6_PASSWORD=$Password" `
    -e "K6_RUN_ID=$RunId" `
    -e "GATEWAY_INTERNAL_SECRET=$GatewaySecret" `
    -e "INTERNAL_SERVICE_TOKEN=$InternalToken" `
    grafana/k6:latest run --summary-export $summaryFile "/scripts/$($s.File)"

  if ($LASTEXITCODE -ne 0) {
    Write-Warning "[k6] Scenario $($s.Name) exited with code $LASTEXITCODE (check threshold summary above)."
  }
}

Write-Host "[k6] Capturing container resource snapshot..."
docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}" | Out-File -FilePath (Join-Path $ResultsDir "docker-stats.txt") -Encoding utf8

if (-not $SkipCleanup) {
  Write-Host "[k6] Cleaning up synthetic benchmark-k6 rows from ppe_incident_db..."
  Get-Content (Join-Path $PSScriptRoot "cleanup-benchmark-data.sql") -Raw | docker exec -i ppe_postgres psql -U $PgUser -d ppe_incident_db
}

Write-Host "[k6] Done. Summaries written to $ResultsDir"
