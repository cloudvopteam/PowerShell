# =================================================================================================
# 스크립트 이름: Group Policy Update Checker (그룹 정책 업데이트 확인기)
# 설명:
# 이 스크립트는 원격 컴퓨터 목록(CSV)을 읽어와서 각 컴퓨터의 그룹 정책(Group Policy) 업데이트 성공/실패 시간을 확인합니다.
# 확인된 결과는 지정된 폴더에 날짜 및 시간 정보가 포함된 CSV 파일로 저장됩니다.
#
# 주요 기능:
# 1. 관리자 비밀번호를 안전하게 입력받음.
# 2. CSV 파일에서 대상 컴퓨터 목록을 읽어옴.
# 3. 효율적인 처리를 위해 컴퓨터 목록을 30개씩 나누어(Batch) 처리.
# 4. 각 컴퓨터에 원격 접속하여 이벤트 로그를 조회 (ID 1006: 실패, ID 1501: 성공).
# 5. 결과를 종합하여 CSV 파일로 저장.
# =================================================================================================

# -------------------------------------------------------------------------------------------------
# 1. 관리자 자격 증명 생성
# -------------------------------------------------------------------------------------------------

# Read-Host: 사용자로부터 입력을 받습니다.
# -AsSecureString: 입력한 문자를 화면에 보여주지 않고 암호화된 문자열로 저장하여 보안을 유지합니다.
# -Prompt: 사용자에게 입력을 요청할 때 보여줄 메시지입니다.
$password = Read-Host -AsSecureString -Prompt "Enter your password"

# New-Object System.Management.Automation.PSCredential:
# 입력받은 비밀번호와 사용자 이름("vdi\vdi_admin")을 사용하여 자격 증명(Credential) 객체를 만듭니다.
# 이 자격 증명은 나중에 원격 컴퓨터에 접속할 때 사용됩니다.
$cred = New-Object System.Management.Automation.PSCredential("vdi\vdi_admin", $password)

# -------------------------------------------------------------------------------------------------
# 2. 파일 경로 설정 및 확인
# -------------------------------------------------------------------------------------------------

# $csvPath: 컴퓨터 목록이 들어있는 CSV 파일의 경로를 변수에 저장합니다.
$csvPath = "C:\temp\CommandFiles\Gpupdate_Time_Check\computerlist.csv"

# $resultFolder: 결과 파일을 저장할 폴더 경로를 변수에 저장합니다.
$resultFolder = "C:\temp\CommandFiles\Gpupdate_Time_Check\result"

# Test-Path: 해당 경로에 파일이 존재하는지 확인합니다.
# -not: 뒤에 오는 조건의 반대를 의미합니다. 즉, 파일이 "없다면"을 검사합니다.
if (-not (Test-Path $csvPath)) {
    # Write-Host: 화면(콘솔)에 메시지를 출력합니다.
    # -ForegroundColor Red: 글자 색상을 빨간색으로 지정하여 오류임을 강조합니다.
    Write-Host "$csvPath is not found." -ForegroundColor Red
    
    # exit 1: 스크립트를 즉시 종료합니다. 숫자 1은 에러가 발생했음을 나타내는 관례적인 코드입니다.
    exit 1
}

# 결과 폴더가 존재하는지 확인하고, 없다면 새로 만듭니다.
if (-not (Test-Path $resultFolder)) {
    # New-Item: 새로운 파일이나 폴더를 만듭니다.
    # -ItemType Directory: 만들 대상이 '폴더(디렉토리)'임을 지정합니다.
    # -Force: 이미 존재하는 경우에도 에러 없이 진행하거나, 필요한 상위 폴더까지 한 번에 만듭니다.
    # | Out-Null: 명령어의 실행 결과(생성된 폴더 정보)를 화면에 출력하지 않고 버립니다. 깔끔한 화면을 위해 사용합니다.
    New-Item -ItemType Directory -Path $resultFolder -Force | Out-Null
}

# -------------------------------------------------------------------------------------------------
# 3. 컴퓨터 목록 가져오기 및 배치(Batch) 설정
# -------------------------------------------------------------------------------------------------

# Import-Csv: CSV 파일을 읽어서 데이터를 객체 형태로 가져옵니다.
# $vmList 변수에는 CSV 파일의 각 줄이 하나의 객체로 저장됩니다.
$vmList = Import-Csv -Path $csvPath

# 컴퓨터 목록이 비어있는지 확인합니다.
# -not $vmList: 변수가 비어있거나 null인 경우.
# $vmList.Count -eq 0: 데이터 개수가 0인 경우.
if (-not $vmList -or $vmList.Count -eq 0) {
    # Write-Error: 에러 메시지를 출력합니다. Write-Host와 달리 에러 스트림에 기록됩니다.
    Write-Error "Computer list is empty."
    exit 1
}

# 한 번에 처리할 컴퓨터의 개수를 설정합니다 (30개씩).
# 너무 많은 컴퓨터를 동시에 처리하면 시스템에 부하를 줄 수 있으므로 나누어 처리합니다.
$batchSize = 30

# 전체 컴퓨터 개수를 확인합니다.
$totalVMs = $vmList.Count

# 전체 작업을 몇 번 나누어 진행할지 계산합니다.
# [Math]::Ceiling(): 소수점이 있을 경우 무조건 올림 처리합니다. (예: 31개 컴퓨터 / 30 = 1.03 -> 2번 배)
$batches = [Math]::Ceiling($totalVMs / $batchSize)

# -------------------------------------------------------------------------------------------------
# 4. 결과 저장 준비
# -------------------------------------------------------------------------------------------------

# Get-Date: 현재 날짜와 시간을 가져옵니다.
# -Format "yyyyMMdd_HHmmss": 파일 이름에 쓰기 좋게 "20231025_143000" 같은 형식으로 변환합니다.
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"

# Join-Path: 폴더 경로와 파일 이름을 안전하게 합쳐줍니다. (중간에 \를 자동으로 처리)
$outputFile = Join-Path $resultFolder "$($timestamp)_Gpupdate_Time_Check.csv"

# 결과를 저장할 리스트(목록)를 만듭니다.
# System.Collections.Generic.List[PSObject]: 크기가 유동적으로 변하는 리스트 객체입니다. 속도가 빠릅니다.
$finalResult = New-Object System.Collections.Generic.List[PSObject]

# -------------------------------------------------------------------------------------------------
# 5. 원격 컴퓨터에서 실행할 작업 정의 (ScriptBlock)
# -------------------------------------------------------------------------------------------------

# ScriptBlock({ ... }): 원격 컴퓨터로 전송해서 그곳에서 실행할 코드 덩어리입니다.
$remoteScriptBlock = {
    # 조회할 로그의 이름 (시스템 로그)
    $logName = "System"
    # 조회할 제공자 이름 (그룹 정책)
    $provider = "Microsoft-Windows-GroupPolicy"
    # 검색을 시작할 시간 설정 (현재로부터 3개월 전까지 조회)
    $startTime = (Get-Date).AddMonths(-3)

    # -----------------------------------------------------------------------------------------
    # 실패 이벤트 조회 (ID: 1006 - 그룹 정책 처리 실패)
    # -----------------------------------------------------------------------------------------
    # Get-WinEvent: 윈도우 이벤트 로그를 검색하는 명령어입니다.
    # -FilterHashtable: 검색 조건을 해시테이블(@{ Key = Value }) 형태로 지정합니다. 빠르고 효율적입니다.
    $failEvent = Get-WinEvent -FilterHashtable @{
        LogName = $logName          # 로그 종류: System
        ProviderName = $provider    # 제공자: GroupPolicy
        ID = 1006                   # 이벤트 ID: 1006 (오류/실패)
        StartTime = $startTime      # 언제부터: 3개월 전부터
    } -ErrorAction SilentlyContinue | Sort-Object TimeCreated | Select-Object -First 1
    # -ErrorAction SilentlyContinue: 해당 이벤트가 없어도 에러를 띄우지 않고 조용히 넘어갑니다.
    # Sort-Object TimeCreated: 발생 시간 순서로 정렬합니다. (기본 오름차순: 옛날 -> 최신)
    # Select-Object -First 1: 가장 처음에 오는 1개만 선택합니다. (즉, 가장 오래된 실패 기록)

    if ($failEvent) {
        # 실패 이벤트가 있다면 그 시간을 저장합니다.
        $failTime = $failEvent.TimeCreated

        # -------------------------------------------------------------------------------------
        # 성공 이벤트 조회 (ID: 1501 - 그룹 정책 적용 성공)
        # -------------------------------------------------------------------------------------
        # 실패 이벤트가 발생한 이후에 성공한 기록이 있는지 찾습니다.
        $successEvent = Get-WinEvent -FilterHashtable @{
            LogName = $logName
            ProviderName = $provider
            ID = 1501                   # 이벤트 ID: 1501 (성공)
            StartTime = $startTime      # 검색 시작 시간
            EndTime = $failTime         # 검색 종료 시간 (실패했던 그 시간 전까지만 조회)
        } -ErrorAction SilentlyContinue | Sort-Object TimeCreated -Descending | Select-Object -First 1
        # Sort-Object TimeCreated -Descending: 최신 시간 -> 옛날 시간 순으로 정렬.
        # Select-Object -First 1: 가장 최신 성공 기록 1개를 선택.
       
        # 성공 이벤트가 있으면 시간을, 없으면 빈 문자열을 저장합니다.
        $successTime = if ($successEvent) { $successEvent.TimeCreated } else { "" }
    }
    else {
        # 실패 이벤트가 발견되지 않았다면
        $failTime = "Not Found"
        $successTime = ""
    }

    # -----------------------------------------------------------------------------------------
    # 결과 객체 생성 및 반환
    # -----------------------------------------------------------------------------------------
    # [PSCustomObject]: 원하는 속성을 가진 사용자 지정 객체를 만듭니다.
    # 이 객체가 원격에서 로컬 컴퓨터로 전송되어 결과로 수집됩니다.
    [PSCustomObject]@{
        ComputerName = $env:COMPUTERNAME  # 원격 컴퓨터의 이름
        Fail1006Time = $failTime          # 실패 시간
        Success1501Time = $successTime    # 성공 시간
        Status = "Collected"              # 상태: 수집 완료
    }
}

# -------------------------------------------------------------------------------------------------
# 6. 배치 단위로 루프(반복) 실행
# -------------------------------------------------------------------------------------------------

# for 문: 0부터 배치 개수만큼 반복합니다.
for ($i = 0; $i -lt $batches; $i++) {
    # `n: 줄바꿈
    # 진행 상황을 화면에 출력합니다.
    Write-Host "`n--- Batch $($i + 1) / $batches ---" -ForegroundColor Cyan

    # 현재 배치의 시작 인덱스와 끝 인덱스를 계산합니다.
    $startIndex = $i * $batchSize
    # [Math]::Min: 마지막 배치의 경우 전체 개수를 넘지 않도록 작은 값을 선택합니다.
    $endIndex = [Math]::Min($startIndex + $batchSize - 1, $totalVMs - 1)
    
    # 인덱스가 유효한지 확인하고 해당 범위의 컴퓨터 목록을 가져옵니다.
    if ($startIndex -le $endIndex) {
        $currentBatch = $vmList[$startIndex..$endIndex]
    } else {
        continue # 범위가 잘못된 경우 다음 반복으로 넘어갑니다.
    }

    # 세션(Session)을 저장할 해시테이블을 초기화합니다.
    $sessions = @{}

    # -----------------------------------------------------------------------------------------
    # 각 컴퓨터에 연결 (세션 생성)
    # -----------------------------------------------------------------------------------------
    foreach ($vm in $currentBatch) {
        # CSV 파일의 헤더 이름이 다양할 수 있으므로 안전하게 컴퓨터 이름을 가져옵니다.
        # ComputerName, Name, 혹은 첫 번째 컬럼 값을 사용합니다.
        $vmName = if ($vm.PSObject.Properties['ComputerName']) {
            $vm.ComputerName
        } elseif ($vm.PSObject.Properties['Name']) {
            $vm.Name
        } else {
            # 헤더 이름을 모를 경우 첫 번째 값을 사용
            $vm.PSObject.Properties[0].Value
        }

        # 컴퓨터 이름이 비어있지 않은 경우에만 실행
        # [string]::IsNullOrWhiteSpace: 문자열이 비어있거나 공백만 있는지 확인하는 .NET 함수
        if (-not [string]::IsNullOrWhiteSpace($vmName)) {
            $vmName = $vmName.Trim().ToUpper() # 공백 제거 및 대문자 변환

            try {
                # New-PSSession: 원격 컴퓨터와 지속적인 연결(세션)을 맺습니다.
                # -ErrorAction Stop: 에러가 발생하면 즉시 catch 블록으로 이동합니다.
                $sess = New-PSSession -ComputerName $vmName -Credential $cred -ErrorAction Stop
                
                # 성공적으로 연결된 세션을 저장합니다.
                $sessions[$vmName] = $sess
                Write-Host "Connected to $vmName" -ForegroundColor Green
            }
            catch {
                # 연결 실패 시 실행되는 블록 (예외 처리)
                # $_: 발생한 에러 정보를 담고 있는 변수입니다.
                Write-Host "$vmName Connection Failed: $_" -ForegroundColor Red
                
                # 실패한 컴퓨터 정보도 결과 목록에 추가합니다.
                $finalResult.Add([PSCustomObject]@{
                    ComputerName = $vmName
                    Fail1006Time = "N/A"
                    Success1501Time = "N/A"
                    Status = "Connection Failed"
                })
            }
        }
    }
    
    # -----------------------------------------------------------------------------------------
    # 생성된 세션에서 병렬 작업 실행
    # -----------------------------------------------------------------------------------------
    if ($sessions.Count -gt 0) {
        $jobs = @()
        
        # 연결된 모든 세션에 대해 명령을 실행합니다.
        foreach ($sess in $sessions.Values) {
            # Invoke-Command: 원격 세션에서 코드($remoteScriptBlock)를 실행합니다.
            # -AsJob: 결과를 기다리지 않고 백그라운드 작업(Job)으로 실행합니다. (비동기 처리로 속도 향상)
            $jobs += Invoke-Command -Session $sess -ScriptBlock $remoteScriptBlock -AsJob
        }

        # 실행된 작업(Job)들이 완료되기를 기다리고 결과를 받습니다.
        foreach ($job in $jobs) {
            # Receive-Job: 작업의 결과를 받아옵니다.
            # -Wait: 작업이 끝날 때까지 기다립니다.
            Receive-Job -Job $job -Wait | ForEach-Object {
                # 받아온 결과를 최종 결과 리스트에 추가합니다.
                $finalResult.Add($_)
            }
            # Remove-Job: 완료된 작업은 메모리에서 지워줍니다.
            Remove-Job -Job $job
        }

        # -------------------------------------------------------------------------------------
        # 세션 정리
        # -------------------------------------------------------------------------------------
        # 이번 배치에서 사용한 연결(세션)을 모두 닫습니다.
        foreach ($sess in $sessions.Values) {
            Remove-PSSession -Session $sess -ErrorAction SilentlyContinue
        }
    }
}

# -------------------------------------------------------------------------------------------------
# 7. 결과 파일 저장
# -------------------------------------------------------------------------------------------------

# $finalResult: 수집된 모든 결과를 파이프라인(|)으로 넘깁니다.
$finalResult |
    Select-Object ComputerName, Fail1006Time, Success1501Time, Status | # 원하는 속성만 선택해서 순서를 지정합니다.
    Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 # CSV 파일로 저장합니다.
    # -NoTypeInformation: CSV 파일 첫 줄에 붙는 불필요한 타입 정보를 제거합니다.
    # -Encoding UTF8: 한글 등의 문자가 깨지지 않도록 UTF8 인코딩을 사용합니다.

# 완료 메시지 출력
Write-Host "`n✅ Completed"
Write-Host "Result saved to $outputFile"