# Inicia a demonstracao inteira. Nao altera o .env nem envia vendas reais.
param([switch]$SemNavegador)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$backend = Join-Path $PSScriptRoot 'backend'
$frontend = Join-Path $PSScriptRoot 'frontend'
$logs = Join-Path $PSScriptRoot '.demo-logs'
$processos = @()

function Executar($programa, $argumentos) {
    & $programa @argumentos
    if ($LASTEXITCODE -ne 0) { throw "Falha ao executar $programa. Confira a mensagem acima." }
}

try {
    foreach ($porta in @(8000, 5173)) {
        $conexao = New-Object System.Net.Sockets.TcpClient
        $emUso = $false
        try { $conexao.Connect('127.0.0.1', $porta); $emUso = $true } catch {} finally { $conexao.Dispose() }
        if ($emUso) {
            throw "A porta $porta ja esta em uso. Se o Flow ja estiver aberto, acesse http://127.0.0.1:5173. Caso contrario, feche o servidor que ocupa essa porta e tente novamente."
        }
    }
    if (-not (Get-Command node -ErrorAction SilentlyContinue) -or -not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
        throw 'Instale Node.js 22 ou superior (https://nodejs.org), reabra o terminal e tente novamente.'
    }
    $nodeVersao = (& node --version).Trim().TrimStart('v')
    if ([int]($nodeVersao.Split('.')[0]) -lt 22) { throw 'Use Node.js 22 ou superior.' }
    $python = Join-Path $backend '.venv\Scripts\python.exe'
    if (-not (Test-Path $python)) {
        if (Get-Command uv -ErrorAction SilentlyContinue) {
            Executar uv @('venv', (Join-Path $backend '.venv'), '--python', '3.12')
        } elseif (Get-Command py -ErrorAction SilentlyContinue) {
            Executar py @('-3.12', '-m', 'venv', (Join-Path $backend '.venv'))
        } elseif (Get-Command python -ErrorAction SilentlyContinue) {
            Executar python @('-m', 'venv', (Join-Path $backend '.venv'))
        } else { throw 'Instale Python 3.12 (https://www.python.org/downloads/) marcando Add Python to PATH.' }
    }
    Write-Host '[1/4] Instalando dependencias do backend...' -ForegroundColor Cyan
    if (Get-Command uv -ErrorAction SilentlyContinue) {
        $env:UV_CACHE_DIR = Join-Path $logs 'uv-cache'
        Executar uv @('pip', 'install', '--python', $python, '-r', (Join-Path $backend 'requirements.txt'))
    } else { Executar $python @('-m', 'pip', 'install', '-r', (Join-Path $backend 'requirements.txt')) }
    Write-Host '[2/4] Preparando a interface...' -ForegroundColor Cyan
    Push-Location $frontend
    try {
        Executar npm.cmd @('ci', '--no-audit', '--no-fund')
        $env:VITE_API_URL = 'http://127.0.0.1:8000'
        $env:VITE_USE_MOCK = 'false'
        Executar npm.cmd @('run', 'build')
    } finally { Pop-Location }
    # Variaveis do processo prevalecem sobre o .env existente.
    $env:LLM_MODE = 'mock'
    $env:REVGAS_MODO = 'offline'
    $env:EMBEDDINGS = 'tfidf'
    $env:FLOW_DB_PATH = Join-Path $backend 'data\demo.db'
    $env:FLOW_INDEX_DIR = Join-Path $backend 'data\demo-index'
    $env:CORS_ORIGINS = 'http://127.0.0.1:5173,http://localhost:5173'
    # Valores nao vazios evitam que load_dotenv reative webhooks do .env.
    $env:N8N_WEBHOOK_URL = ' '
    $env:N8N_HANDOFF_WEBHOOK_URL = ' '
    New-Item -ItemType Directory -Force -Path $logs | Out-Null
    Write-Host '[3/4] Iniciando backend e interface...' -ForegroundColor Cyan
    $processos += Start-Process -FilePath $python -ArgumentList @('-m', 'uvicorn', 'app.main:app', '--host', '127.0.0.1', '--port', '8000') -WorkingDirectory $backend -WindowStyle Hidden -RedirectStandardOutput (Join-Path $logs 'backend.log') -RedirectStandardError (Join-Path $logs 'backend-error.log') -PassThru
    $processos += Start-Process -FilePath (Get-Command node).Source -ArgumentList @('node_modules/vite/bin/vite.js', 'preview', '--host', '127.0.0.1', '--port', '5173', '--strictPort') -WorkingDirectory $frontend -WindowStyle Hidden -RedirectStandardOutput (Join-Path $logs 'frontend.log') -RedirectStandardError (Join-Path $logs 'frontend-error.log') -PassThru
    $pronto = $false
    for ($tentativa = 0; $tentativa -lt 60; $tentativa++) {
        if ($processos | Where-Object { $_.HasExited }) { throw "Um servidor encerrou. Consulte os arquivos em $logs." }
        try {
            $saude = Invoke-RestMethod 'http://127.0.0.1:8000/api/health' -TimeoutSec 2
            $pagina = Invoke-WebRequest 'http://127.0.0.1:5173' -UseBasicParsing -TimeoutSec 2
            if ($saude.ok -and $pagina.StatusCode -eq 200) { $pronto = $true; break }
        } catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $pronto) { throw "Os servidores nao ficaram prontos. Consulte $logs." }
    Write-Host '[4/4] Pronto! http://127.0.0.1:5173' -ForegroundColor Green
    Write-Host 'Demonstracao sem IA externa e sem vendas reais. Mantenha esta janela aberta.'
    Write-Host 'Para encerrar os dois servidores, pressione Ctrl+C nesta janela.'
    if (-not $SemNavegador) { Start-Process 'http://127.0.0.1:5173' }
    while ($true) {
        Start-Sleep -Seconds 2
        if ($processos | Where-Object { $_.HasExited }) { throw "Um servidor encerrou. Consulte $logs." }
    }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally {
    foreach ($processo in $processos) {
        if (-not $processo.HasExited) { Stop-Process -Id $processo.Id -ErrorAction SilentlyContinue }
    }
}
