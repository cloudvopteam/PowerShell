#Requires -Version 5.1


<#
.SYNOPSIS
    Citrix VDA 머신을 한 대씩 순차 재부팅합니다.
.DESCRIPTION
    1) 유지보수 모드(접속 차단)로 전환
    2) 세션이 종료될 때까지 대기 (옵션: 세션 연결 VM 제외)
    3) 재부팅 (New-BrokerHostingPowerAction)
    4) 전원 ON + 등록(Registered) 상태까지 대기
    5) 옵션으로 유지보수 모드 해제
.PARAMETER DeliveryGroupName
    대상 Delivery Group 이름
.PARAMETER CatalogName
    대상 Machine Catalog 이름
.PARAMETER MachineName
    특정 머신 이름(복수 가능). DOMAIN\HOST 또는 HOST
.PARAMETER DrainTimeoutMinutes
    세션 종료 대기 시간(분)
.PARAMETER PostRebootWaitMinutes
    재부팅 후 정상 등록 대기 시간(분)
.PARAMETER BetweenRebootsSeconds
    머신 간 대기 시간(초)
.PARAMETER SkipActiveSessionAfterDrain
    세션 드레인 시간이 초과되면, 세션이 연결된 VM을 재부팅 대상에서 제외
.PARAMETER SkipActiveSessionImmediately
    세션이 남아 있으면 타임아웃 전이라도 즉시 재부팅 대상에서 제외
.PARAMETER ClearMaintenanceMode
    재부팅 성공 후 유지보수 모드 해제
.EXAMPLE
    .\Invoke-SequentialVdiReboot.ps1 -DeliveryGroupName "VDI-Prod" -WhatIf
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    # 아래 3개 중 하나를 지정하거나, vmlist.csv 파일을 사용하십시오.
    # - DeliveryGroupName: Delivery Group 기준으로 대상 조회
    # - CatalogName      : Machine Catalog 기준으로 대상 조회
    # - MachineName      : 특정 머신 이름 목록을 직접 지정
    [Parameter(Mandatory = $false)]
    [string]$DeliveryGroupName,

    [Parameter(Mandatory = $false)]
    [string]$CatalogName,

    [Parameter(Mandatory = $false)]
    [string[]]$MachineName,

    # 세션 종료 대기 시간(분)
    # - 세션이 종료될 때까지 기다리는 최대 시간입니다.
    # - 1~180분 범위로 제한됩니다.
    [ValidateRange(1, 180)]
    [int]$DrainTimeoutMinutes = 1,

    # 재부팅 후 등록 완료까지 대기 시간(분)
    # - PowerState=On AND RegistrationState=Registered가 될 때까지 대기합니다.
    [ValidateRange(1, 180)]
    [int]$PostRebootWaitMinutes = 10,

    # 다음 머신으로 넘어가기 전 대기 시간(초)
    # - 동시에 여러 대가 재부팅되는 것을 피하기 위한 딜레이입니다.
    [ValidateRange(0, 600)]
    [int]$BetweenRebootsSeconds = 30,

    # 세션 드레인 시간이 초과되면, 세션이 연결된 VM을 재부팅 대상에서 제외
    # - 사용자가 로그오프하지 않으면 해당 VM을 건너뜁니다.
    [Alias('ForceLogoffAfterDrain')]
    [switch]$SkipActiveSessionAfterDrain,

    # 세션이 남아 있으면 타임아웃 전이라도 즉시 재부팅 대상에서 제외
    # - 운영 중인 세션이 있으면 바로 스킵하는 안전 옵션입니다.
    [switch]$SkipActiveSessionImmediately,

    # 재부팅 성공 시 유지보수 모드 해제
    # - 재부팅 후 정상 등록까지 확인되면 유지보수 모드를 끕니다.
    [switch]$ClearMaintenanceMode,

    # 인터랙티브 모드 비활성화(자동 실행용)
    # - 질문/선택 입력을 건너뛰고 파라미터/CSV만으로 실행합니다.
    [switch]$NonInteractive,

    # FQDN에서 제거할 DNS 접미사(비워두면 USERDNSDOMAIN 사용)
    # - 예: "HOST1.corp.local" -> "HOST1"
    [string]$DnsSuffixToTrim
)

begin {
    # 로그 파일 경로를 스크립트 폴더 기준으로 생성합니다.
    # 실행마다 타임스탬프를 붙여 기록을 분리합니다.
    $LogFilePath = Join-Path -Path $PSScriptRoot -ChildPath ("Invoke-VdaRollingReboot_{0}.log" -f (Get-Date -Format "yyyyMMdd_HHmmss"))

    # 로깅 헬퍼 함수
    # - 화면 출력 + 파일 기록을 한 번에 처리합니다.
    function Write-Log {
        param(
            [string]$Message,
            [string]$Type = "정보",
            [ConsoleColor]$Color = "White"
        )
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $logMsg = "[$timestamp] [$Type] $Message"
        Write-Host $logMsg -ForegroundColor $Color
        try {
            $logMsg | Out-File -FilePath $LogFilePath -Append -Encoding UTF8
        }
        catch {
            Write-Host "[WARN] 로그 파일 기록 실패: $_" -ForegroundColor Yellow
        }
    }
    Write-Log "로그 파일: $LogFilePath" "정보" "Gray"

    # 입력된 머신 이름을 정규화합니다.
    # - 앞/뒤 공백, 따옴표 제거
    # - FQDN의 DNS 접미사 제거
    function Normalize-MachineInput {
        param(
            [Parameter(Mandatory)]
            [string]$Name
        )
        $value = $Name.Trim().Trim('"').Trim("'")
        if (-not $value) { return $null }

        # DNS 접미사가 지정되지 않으면 USERDNSDOMAIN을 사용합니다.
        $suffix = $DnsSuffixToTrim
        if (-not $suffix) { $suffix = $env:USERDNSDOMAIN }
        if ($suffix) {
            $suffix = $suffix.Trim().Trim('.')
            $suffixWithDot = ".$suffix"
            if ($value.EndsWith($suffixWithDot, [System.StringComparison]::OrdinalIgnoreCase)) {
                $value = $value.Substring(0, $value.Length - $suffixWithDot.Length)
            }
        }

        return $value
    }

    # Citrix Broker Filter에서 사용하는 문자열 이스케이프 처리
    # (작은따옴표를 두 번으로 변경)
    function Escape-FilterValue {
        param(
            [Parameter(Mandatory)]
            [string]$Value
        )
        return $Value.Replace("'", "''")
    }

    # Y/N 형태의 입력을 받는 헬퍼 함수
    function Read-YesNo {
        param(
            [string]$Prompt,
            [bool]$Default = $false
        )
        $suffix = if ($Default) { " [Y/n]" } else { " [y/N]" }
        while ($true) {
            $answer = (Read-Host "$Prompt$suffix").Trim()
            if ($answer -eq "") { return $Default }
            if ($answer -match '^(y|yes)$') { return $true }
            if ($answer -match '^(n|no)$') { return $false }
            Write-Host "y 또는 n으로 입력해 주세요." -ForegroundColor Yellow
        }
    }

    # 번호 선택 입력을 받는 헬퍼 함수
    function Read-Choice {
        param(
            [string]$Prompt,
            [string[]]$Options,
            [int]$DefaultIndex = 1
        )
        while ($true) {
            Write-Host $Prompt -ForegroundColor Cyan
            for ($i = 0; $i -lt $Options.Count; $i++) {
                Write-Host ("  {0}) {1}" -f ($i + 1), $Options[$i])
            }
            $defaultNote = if ($DefaultIndex -gt 0) { " (기본값: $DefaultIndex)" } else { "" }
            $input = (Read-Host "선택 번호를 입력하세요$defaultNote").Trim()
            if ($input -eq "" -and $DefaultIndex -gt 0) { return $DefaultIndex }
            if ($input -match '^\d+$') {
                $num = [int]$input
                if ($num -ge 1 -and $num -le $Options.Count) { return $num }
            }
            Write-Host "올바른 번호를 입력해 주세요." -ForegroundColor Yellow
        }
    }

    # 입력된 머신 이름을 다양한 방식으로 조회합니다.
    # - 입력 그대로
    # - DOMAIN\NAME 보정
    # - MachineName/HostedMachineName/DNSName 필터 조회
    function Resolve-BrokerMachine {
        param(
            [Parameter(Mandatory)]
            [string]$Name
        )

        $candidates = @($Name)
        if ($Name -match '\\') {
            $short = $Name.Split('\')[-1]
            if ($short -and ($short -ne $Name)) { $candidates += $short }
        }
        if ($Name -match '\.') {
            $short = $Name.Split('.')[0]
            if ($short -and ($short -ne $Name)) { $candidates += $short }
        }

        foreach ($candidate in ($candidates | Select-Object -Unique)) {
            # 1) 입력 그대로 조회
            try {
                $result = @(Get-BrokerMachine -MachineName $candidate -ErrorAction Stop)
                if ($result.Count -gt 0) { return $result }
            }
            catch { }

            # 2) DOMAIN\NAME 형식이 아니라면 현재 도메인 붙여 재시도
            if ($candidate -notmatch '\\') {
                $domain = $env:USERDOMAIN
                if ($domain) {
                    try {
                        $result = @(Get-BrokerMachine -MachineName "$domain\$candidate" -ErrorAction Stop)
                        if ($result.Count -gt 0) { return $result }
                    }
                    catch { }
                }
            }

            # 3) MachineName 필드가 DOMAIN\NAME인 경우를 고려한 필터 검색
            try {
                $escaped = Escape-FilterValue -Value $candidate
                $filter = "MachineName -like '*\\$escaped'"
                $result = @(Get-BrokerMachine -Filter $filter -MaxRecordCount 10000 -ErrorAction Stop)
                if ($result.Count -gt 0) { return $result }
            }
            catch { }

            # 4) Hypervisor/VM 이름(HostedMachineName)으로 조회
            try {
                $escaped = Escape-FilterValue -Value $candidate
                $filter = "HostedMachineName -eq '$escaped'"
                $result = @(Get-BrokerMachine -Filter $filter -MaxRecordCount 10000 -ErrorAction Stop)
                if ($result.Count -gt 0) { return $result }
            }
            catch { }

            # 5) DNS 이름으로 조회
            try {
                $escaped = Escape-FilterValue -Value $candidate
                $filter = "DNSName -eq '$escaped'"
                $result = @(Get-BrokerMachine -Filter $filter -MaxRecordCount 10000 -ErrorAction Stop)
                if ($result.Count -gt 0) { return $result }
            }
            catch { }
        }

        return @()
    }

    # 기본 CSV 파일은 스크립트와 같은 폴더에 있는 vmlist.csv 입니다.
    $csvFile = Join-Path -Path $PSScriptRoot -ChildPath "vmlist.csv"
    $csvMachineNames = @()
    $csvFileExists = Test-Path $csvFile
    $createdCsvTemplate = $false

    # vmlist.csv 파일 확인 및 로드
    # - MachineName 컬럼이 있으면 그것을 사용합니다.
    # - 없으면 첫 번째 컬럼을 fallback으로 사용합니다.
    if ($csvFileExists) {
        try {
            $csvData = Import-Csv $csvFile -ErrorAction Stop
            $header = $null
            if ($csvData -and $csvData[0]) {
                $header = ($csvData[0].PSObject.Properties | Select-Object -First 1).Name
            }

            if ($csvData.MachineName) {
                $rawNames = $csvData.MachineName
                $csvMachineNames = $rawNames | ForEach-Object { Normalize-MachineInput -Name $_ } | Where-Object { $_ }
                Write-Log "vmlist.csv 파일에서 $( $csvMachineNames.Count )대의 머신 정보를 읽어왔습니다. (경로: $csvFile)" "정보" "Cyan"
                $changed = @()
                for ($i = 0; $i -lt $rawNames.Count; $i++) {
                    $raw = $rawNames[$i]
                    $norm = Normalize-MachineInput -Name $raw
                    if ($raw -ne $norm -and $norm) { $changed += "'$raw' -> '$norm'" }
                }
                if ($changed.Count -gt 0) {
                    Write-Log "정규화된 이름: $($changed -join ', ')" "정보" "Gray"
                }
            }
            elseif ($header) {
                $rawNames = $csvData | ForEach-Object { $_.$header }
                $csvMachineNames = $rawNames | ForEach-Object { Normalize-MachineInput -Name $_ } | Where-Object { $_ }
                Write-Log "vmlist.csv에 'MachineName' 헤더가 없어 '$header' 컬럼을 사용합니다." "경고" "Yellow"
                Write-Log "vmlist.csv 파일에서 $( $csvMachineNames.Count )대의 머신 정보를 읽어왔습니다. (경로: $csvFile)" "정보" "Cyan"
            }
            else {
                Write-Log "vmlist.csv 파일에 'MachineName' 헤더가 없습니다." "경고" "Yellow"
            }
        }
        catch {
            Write-Log "vmlist.csv 파일을 읽는 중 오류가 발생했습니다: $_" "오류" "Red"
        }
    }

    # NonInteractive 모드가 아니면, 대상 선택과 옵션을 대화형으로 안내합니다.
    if (-not $NonInteractive) {
        $sourceOptions = @()
        if ($csvFileExists) { $sourceOptions += "vmlist.csv의 머신 목록 사용" }
        else { $sourceOptions += "vmlist.csv 템플릿 생성" }
        $sourceOptions += "DeliveryGroupName 기준으로 조회"
        $sourceOptions += "CatalogName 기준으로 조회"
        $sourceOptions += "MachineName을 직접 입력"

        $defaultIndex = if ($csvFileExists) { 1 } else { 2 }
        $choiceIndex = Read-Choice -Prompt "재부팅 대상 목록을 선택하세요:" -Options $sourceOptions -DefaultIndex $defaultIndex

        $selectedOption = $sourceOptions[$choiceIndex - 1]
        switch ($selectedOption) {
            "vmlist.csv의 머신 목록 사용" {
                $DeliveryGroupName = $null
                $CatalogName = $null
                $MachineName = $null
                if (-not $csvMachineNames) {
                    throw "vmlist.csv에 MachineName 목록이 없습니다. 파일을 확인해 주세요."
                }
            }
            "vmlist.csv 템플릿 생성" {
                $DeliveryGroupName = $null
                $CatalogName = $null
                $MachineName = $null
                if (-not (Test-Path $csvFile)) {
                    "MachineName`nVM-NAME-001`nVM-NAME-002" | Set-Content -LiteralPath $csvFile -Encoding Ascii
                    Write-Log "vmlist.csv 템플릿을 생성했습니다: $csvFile" "정보" "Green"
                } else {
                    Write-Log "vmlist.csv 파일이 이미 존재합니다: $csvFile" "경고" "Yellow"
                }
                $createdCsvTemplate = $true
            }
            "DeliveryGroupName 기준으로 조회" {
                $CatalogName = $null
                $MachineName = $null
                $promptSuffix = if ($DeliveryGroupName) { " (Enter 시 '$DeliveryGroupName')" } else { "" }
                $input = (Read-Host ("DeliveryGroupName을 입력하세요{0}" -f $promptSuffix)).Trim()
                if ($input) { $DeliveryGroupName = $input }
            }
            "CatalogName 기준으로 조회" {
                $DeliveryGroupName = $null
                $MachineName = $null
                $promptSuffix = if ($CatalogName) { " (Enter 시 '$CatalogName')" } else { "" }
                $input = (Read-Host ("CatalogName을 입력하세요{0}" -f $promptSuffix)).Trim()
                if ($input) { $CatalogName = $input }
            }
            "MachineName을 직접 입력" {
                $DeliveryGroupName = $null
                $CatalogName = $null
                $input = (Read-Host "머신 이름을 쉼표로 구분해 입력하세요 (예: HOST1,HOST2)").Trim()
                if ($input) {
                    $MachineName = $input.Split(',') |
                        ForEach-Object { Normalize-MachineInput -Name $_ } |
                        Where-Object { $_ }
                }
            }
        }

        # 세션이 있는 VM 처리 방식 선택
        $SkipActiveSessionImmediately = Read-YesNo -Prompt "세션이 있으면 즉시 제외할까요?" -Default:$SkipActiveSessionImmediately
        $SkipActiveSessionAfterDrain = Read-YesNo -Prompt "세션이 연결된 VM은 제외할까요?" -Default:$SkipActiveSessionAfterDrain
        $ClearMaintenanceMode = Read-YesNo -Prompt "재부팅 완료 후 유지보수 모드를 해제할까요?" -Default:$ClearMaintenanceMode
    }

    if ($createdCsvTemplate) {
        Write-Log "vmlist.csv를 편집한 뒤 스크립트를 다시 실행해 주세요." "정보" "Cyan"
        return
    }

    # 대상 조건이 하나도 없으면 중단 (CSV에서도 못 읽어왔고, 파라미터도 없는 경우)
    if (-not ($DeliveryGroupName -or $CatalogName -or $MachineName -or $csvMachineNames)) {
        throw '반드시 -DeliveryGroupName, -CatalogName, -MachineName 중 하나를 지정하거나, 실행 위치에 vmlist.csv 파일이 있어야 합니다.'
    }

    # Citrix Broker 모듈 로딩 및 Mock Fallback 루틴
    # - 실제 환경에서는 Citrix.Broker.Admin.V2 모듈을 사용합니다.
    # - 모듈이 없으면 시뮬레이션(Mock) 모드로 로직만 실행합니다.
    Write-Log "Citrix Broker 모듈을 로드합니다..." "정보" "Gray"
    $IsCitrixLoaded = $false

    try {
        # 1. 모듈 로드 시도
        Import-Module Citrix.Broker.Admin.V2 -ErrorAction Stop
        $IsCitrixLoaded = $true
        Write-Log "Citrix Broker 모듈이 정상적으로 로드되었습니다." "정보" "Green"
    }
    catch {
        try {
            # 2. 스냅인 로드 시도 (구버전 호환)
            Write-Log "모듈 로드 실패. PSSnapin 로드를 시도합니다..." "경고" "Yellow"
            Add-PSSnapin Citrix.Broker.Admin.V2 -ErrorAction Stop
            $IsCitrixLoaded = $true
            Write-Log "Citrix Broker 스냅인이 정상적으로 로드되었습니다." "정보" "Green"
        }
        catch {
            # 3. 로드 실패 -> Mock 모드 활성화
            Write-Log "Citrix SDK를 찾을 수 없습니다. [시뮬레이션(Mock) 모드]로 동작합니다." "경고" "Magenta"
            Write-Log "실제 환경에서는 Citrix PowerShell SDK를 설치해야 합니다." "경고" "Magenta"
            $IsCitrixLoaded = $false
        }
    }

    if (-not $IsCitrixLoaded) {
        # === Mock Functions Definition ===
        # 실제 Citrix 환경이 없을 때 로직 검증을 위해 가짜 함수들을 정의합니다.
        
        function Get-BrokerMachine {
            [CmdletBinding()]
            param(
                [string]$MachineName,
                [string]$DesktopGroupName,
                [string]$CatalogName,
                [string]$Filter,
                [int]$MaxRecordCount
            )
            Write-Log "[Mock] 머신 정보 조회 요청: Name='$MachineName', Group='$DesktopGroupName', Catalog='$CatalogName', Filter='$Filter'" "정보" "DarkGray"
            
            # 테스트용 더미 객체 반환
            if ($MachineName) {
                # 특정 머신 요청 시
                return [PSCustomObject]@{
                    MachineName       = $MachineName
                    PowerState        = 'On'
                    RegistrationState = 'Registered'
                }
            }
            elseif ($DesktopGroupName -or $CatalogName) {
                # 그룹/카탈로그 요청 시 더미 2개 반환
                return @(
                    [PSCustomObject]@{ MachineName = "MOCK-VM-01"; PowerState = 'On'; RegistrationState = 'Registered' },
                    [PSCustomObject]@{ MachineName = "MOCK-VM-02"; PowerState = 'On'; RegistrationState = 'Registered' }
                )
            }
            return @()
        }

        function Set-BrokerMachine {
            [CmdletBinding()]
            param(
                [string]$MachineName,
                [bool]$InMaintenanceMode
            )
            Write-Log "[Mock] 머신 설정 변경: $MachineName (MaintenanceMode: $InMaintenanceMode)" "정보" "DarkGray"
        }

        function Get-BrokerSession {
            [CmdletBinding()]
            param([string]$MachineName)
            # 50% 확률로 세션이 있거나 없는 척 시뮬레이션 (여기서는 항상 없음으로 설정하여 바로 진행하도록 함, 필요 시 수정)
            # Write-Log "[Mock] 세션 조회: $MachineName (세션 없음 반환)" "정보" "DarkGray"
            return $null
        }

        function Stop-BrokerSession {
            [CmdletBinding()]
            param([int]$SessionId)
            Write-Log "[Mock] 세션 강제 종료: ID $SessionId" "정보" "DarkGray"
        }

        function New-BrokerHostingPowerAction {
            [CmdletBinding()]
            param(
                [string]$MachineName,
                [string]$Action
            )
            Write-Log "[Mock] 전원 작업 요청: $MachineName -> $Action" "정보" "Magenta"
        }
    }
}

process {
    $machines = @()

    try {
        # 대상 선택 우선순위:
        # 1) MachineName 파라미터
        # 2) DeliveryGroupName 파라미터
        # 3) CatalogName 파라미터
        # 4) vmlist.csv
        if ($MachineName) {
            foreach ($name in ($MachineName | Select-Object -Unique)) {
                try {
                    $normalized = Normalize-MachineInput -Name $name
                    if (-not $normalized) { continue }
                    $resolved = Resolve-BrokerMachine -Name $normalized
                    if ($resolved.Count -gt 0) {
                        if ($resolved.Count -gt 1) {
                            Write-Log "머신 '$normalized'에 대해 여러 결과가 발견되었습니다. 모두 포함합니다." "경고" "Yellow"
                        }
                        $machines += $resolved
                    } else {
                        Write-Log "머신 '$normalized'을(를) 찾을 수 없습니다." "경고" "Yellow"
                    }
                }
                catch {
                    Write-Log "머신 '$name'을(를) 찾을 수 없습니다: $_" "경고" "Yellow"
                }
            }
        }
        elseif ($DeliveryGroupName) {
            # Delivery Group 기준으로 대상 조회
            $machines = @(Get-BrokerMachine -DesktopGroupName $DeliveryGroupName -MaxRecordCount 10000 -ErrorAction Stop)
        }
        elseif ($CatalogName) {
            # Catalog 기준으로 대상 조회
            $machines = @(Get-BrokerMachine -CatalogName $CatalogName -MaxRecordCount 10000 -ErrorAction Stop)
        }
        elseif ($csvMachineNames) {
            foreach ($name in ($csvMachineNames | Select-Object -Unique)) {
                try {
                    $normalized = Normalize-MachineInput -Name $name
                    if (-not $normalized) { continue }
                    $resolved = Resolve-BrokerMachine -Name $normalized
                    if ($resolved.Count -gt 0) {
                        if ($resolved.Count -gt 1) {
                            Write-Log "머신 '$normalized'에 대해 여러 결과가 발견되었습니다. 모두 포함합니다." "경고" "Yellow"
                        }
                        $machines += $resolved
                    } else {
                        Write-Log "머신 '$normalized'을(를) 찾을 수 없습니다." "경고" "Yellow"
                    }
                }
                catch {
                    Write-Log "머신 '$name'을(를) 찾을 수 없습니다: $_" "경고" "Yellow"
                }
            }
        }
    }
    catch {
        Write-Log "대상 머신 목록을 조회하는 중 오류가 발생했습니다: $_" "오류" "Red"
        return # 심각한 오류이므로 중단
    }

    if ($machines.Count -eq 0) {
        Write-Log "작업 대상 머신이 없습니다." "경고" "Yellow"
        return
    }

    # 이름 기준으로 정렬 및 중복 제거 (MachineName 기준)
    $machines = $machines |
        Group-Object -Property MachineName |
        ForEach-Object { $_.Group[0] } |
        Sort-Object MachineName
    Write-Log "총 $($machines.Count)대의 머신을 처리합니다." "정보" "Cyan"
    Write-Log "대상 목록: $($machines.MachineName -join ', ')" "정보" "Gray"

    foreach ($machine in $machines) {
        $target = $machine.MachineName
        Write-Log "['$target'] 처리를 시작합니다..." "정보" "Cyan"

        try {
            # 1. 세션 드레인 (기존 세션 종료 대기)
            # - 세션이 없으면 바로 재부팅 단계로 진행합니다.
            $drainDeadline = (Get-Date).AddMinutes($DrainTimeoutMinutes)
            $hasActiveSession = $false
            $skipCurrentMachine = $false
            
            while ($true) {
                # 해당 머신의 세션 목록을 조회합니다.
                $sessions = Get-BrokerSession -MachineName $target -ErrorAction Stop
                
                if (-not $sessions) { 
                    Write-Log "['$target'] 활성 세션이 없습니다." "정보" "Gray"
                    $hasActiveSession = $false
                    break 
                }

                $hasActiveSession = $true
                if ($SkipActiveSessionImmediately) {
                    Write-Log "['$target'] 세션이 연결된 상태이므로 즉시 재부팅 대상에서 제외합니다." "경고" "Yellow"
                    $skipCurrentMachine = $true
                    break
                }
                $minutesLeft = [int][Math]::Ceiling(($drainDeadline - (Get-Date)).TotalMinutes)
                Write-Log "['$target'] 세션이 남아 있습니다. 종료를 대기합니다... (남은 시간: $minutesLeft 분)" "정보" "Yellow"

                # 대기 시간 초과 체크
                if ((Get-Date) -gt $drainDeadline) {
                    Write-Log "['$target'] 세션 대기 시간이 초과되었습니다." "경고" "Yellow"
                    
                    if ($SkipActiveSessionAfterDrain) {
                        Write-Log "['$target'] 세션이 연결된 상태이므로 재부팅 대상에서 제외합니다." "경고" "Yellow"
                        $skipCurrentMachine = $true
                    } elseif ($NonInteractive) {
                        Write-Log "['$target'] NonInteractive 모드이므로 세션이 남은 VM은 재부팅 대상에서 제외합니다." "경고" "Yellow"
                        $skipCurrentMachine = $true
                    } else {
                        Write-Log "['$target'] 강제 로그오프 옵션이 꺼져 있어 세션이 남은 상태로 진행합니다." "경고" "Yellow"
                    }
                    break
                }
                Start-Sleep -Seconds 30
            }

            if ($skipCurrentMachine) {
                Write-Log "['$target'] 재부팅 대상이 아니므로 유지보수 모드를 변경하지 않습니다." "정보" "Gray"
                continue
            }

            # 2. 유지보수 모드 전환 (재부팅 대상에만 설정)
            # - 사용자가 접속하지 못하도록 차단합니다.
            if ($PSCmdlet.ShouldProcess($target, '유지보수 모드 설정')) {
                Set-BrokerMachine -MachineName $target -InMaintenanceMode $true -ErrorAction Stop
                Write-Log "['$target'] 유지보수 모드가 설정되었습니다." "정보" "Green"
            }

            # 3. 재부팅 수행 (여기가 핵심!)
            Write-Log "['$target'] 재부팅을 시작합니다..." "정보" "Cyan"
            if ($PSCmdlet.ShouldProcess($target, '재부팅 실행')) {
                # Citrix Power Action으로 재부팅
                New-BrokerHostingPowerAction -MachineName $target -Action Restart -ErrorAction Stop
                Write-Log "['$target'] 재부팅 명령 전송 완료." "정보" "Green"
            } else {
                Write-Log "['$target'] WhatIf 모드: 재부팅 명령을 건너뜁니다." "정보" "Gray"
                # WhatIf일 경우 아래 등록 대기 루프도 의미가 없으므로 continue하거나 시뮬레이션
                # 여기서 continue 하면 다음 머신으로
                continue
            }

            # 4. 재부팅 후 등록 대기
            # - 정상 상태가 될 때까지 30초 간격으로 확인합니다.
            Write-Log "['$target'] 재부팅 후 등록(Registered) 상태를 대기합니다... (최대 $PostRebootWaitMinutes 분)" "정보" "Gray"
            $rebootDeadline = (Get-Date).AddMinutes($PostRebootWaitMinutes)
            
            while ($true) {
                # 잠깐 대기 후 상태 조회 (바로 조회하면 이전 상태일 수 있음)
                Start-Sleep -Seconds 30

                # 재부팅 후 상태 재조회
                $state = Get-BrokerMachine -MachineName $target -ErrorAction Stop
                if (-not $state) {
                    if ((Get-Date) -gt $rebootDeadline) {
                        throw "['$target'] 재부팅 후 등록 대기 시간이 초과되었습니다. (현재 상태: unknown)"
                    }
                    Write-Log "['$target'] 머신 상태를 조회하지 못했습니다. 재시도합니다..." "경고" "Yellow"
                    continue
                }
                $powerState = $state.PowerState
                $regState = $state.RegistrationState

                # 조건: PowerState=On AND RegistrationState=Registered
                $isUp = ($powerState -eq 'On') -and ($regState -eq 'Registered')
                
                if ($isUp) {
                    Write-Log "['$target'] 정상적으로 등록되었습니다. (전원: $powerState, 상태: $regState)" "정보" "Green"
                    break 
                }

                if ((Get-Date) -gt $rebootDeadline) {
                    throw "['$target'] 재부팅 후 등록 대기 시간이 초과되었습니다. (현재 상태: $powerState / $regState)"
                }
                
                Write-Log "['$target'] 대기 중... (전원: $powerState, 상태: $regState)" "정보" "Gray"
            }

            # 5. 유지보수 모드 해제 (옵션)
            if ($ClearMaintenanceMode) {
                if ($PSCmdlet.ShouldProcess($target, '유지보수 모드 해제')) {
                    Set-BrokerMachine -MachineName $target -InMaintenanceMode $false -ErrorAction Stop
                    Write-Log "['$target'] 유지보수 모드가 해제되었습니다." "정보" "Green"
                }
            }

        }
        catch {
            Write-Log "['$target'] 처리 중 오류 발생: $_" "오류" "Red"
            # 개별 머신 실패 시 다음 머신으로 계속 진행 (continue는 foreach 루프의 다음 반복으로)
            continue
        }

        # 다음 머신 처리 전 대기
        if ($BetweenRebootsSeconds -gt 0) {
            Write-Log "다음 머신 처리 전 $($BetweenRebootsSeconds)초 대기합니다." "정보" "Gray"
            Start-Sleep -Seconds $BetweenRebootsSeconds
        }
    }
    
    Write-Log "모든 작업이 완료되었습니다." "정보" "Cyan"
}
