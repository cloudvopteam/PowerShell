<#
.SYNOPSIS
    원격 컴퓨터(NAS)의 볼륨 내 폴더들을 스캔하여 파일 정보를 수집하는 스크립트입니다.
    Checks files in folders on remote volumes (NAS) and collects file information.

.DESCRIPTION
    이 스크립트는 지정된 볼륨 목록(CSV)을 읽어 각 볼륨의 UNC 경로에 연결합니다.
    연결된 드라이브 내의 최상위 폴더를 순회하며 하위 파일들의 수정 시간 등을 수집합니다.
    수집된 결과는 지정된 결과 폴더에 CSV 파일로 저장됩니다.
    
    주요 개선 사항:
    - 매개변수화 (Parameters)
    - 성능 최적화 (System.Collections.Generic.List 사용)
    - 오류 처리 강화 및 리소스 정리 (finally 블록)
    - 한국어 주석 추가

.PARAMETER VolumeListPath
    볼륨 목록이 들어있는 CSV 파일 경로입니다. 기본값: "C:\temp\CommandFiles\CloudDisk_File_Check\volumeList.txt"
    CSV 컬럼 헤더는 'VolumeName', 'UNCPath'를 포함해야 합니다.

.PARAMETER ResultRoot
    결과 CSV 파일이 저장될 루트 디렉토리 경로입니다. 기본값: "C:\temp\CommandFiles\CloudDisk_File_Check\result"

.PARAMETER NasUser
    NAS 연결에 사용할 사용자 이름입니다. 기본값: "vdi\vdi_admin"

.PARAMETER MountDriveLetter
    네트워크 드라이브 연결에 사용할 드라이브 문자입니다. 기본값: "Z:"

.EXAMPLE
    .\clouddisk_file_check.ps1 -NasUser "admin"
#>

# =============================================================================
# 스크립트 설정 및 매개변수 정의
# =============================================================================

# [CmdletBinding()]은 이 스크립트가 PowerShell의 고급 함수 기능을 사용하도록 합니다.
# 예: -Verbose, -Debug 등의 공통 매개변수를 자동으로 지원하게 됩니다.
[CmdletBinding()]
param (
    # [string]은 매개변수의 데이터 형식이 문자열임을 나타냅니다.
    # $VolumeListPath는 검사할 볼륨 목록이 저장된 CSV 파일의 경로를 받습니다.
    # = "..." 부분은 사용자가 값을 입력하지 않았을 때 사용할 기본값입니다.
    [string]$VolumeListPath = "C:\temp\CommandFiles\CloudDisk_File_Check\volumeList.txt",
    
    # $ResultRoot는 결과 파일(CSV)이 저장될 기본 폴더 경로입니다.
    [string]$ResultRoot = "C:\temp\CommandFiles\CloudDisk_File_Check\result",
    
    # $NasUser는 NAS(네트워크 스토리지)에 연결할 때 사용할 사용자 계정 이름입니다.
    [string]$NasUser = "vdi\vdi_admin",
    
    # $MountDriveLetter는 네트워크 경로를 연결할 때 임시로 사용할 드라이브 문자입니다.
    [string]$MountDriveLetter = "Z:",

    # $WaitSeconds는 드라이브 해제 후 대기할 시간(초)입니다.
    [int]$WaitSeconds = 5,

    # $ThrottleBatchSize는 NAS 부하를 줄이기 위해 몇 개 파일마다 잠시 쉬는지 지정합니다.
    [int]$ThrottleBatchSize = 500,

    # $ThrottleDelayMs는 배치 처리 후 대기할 시간(밀리초)입니다.
    [int]$ThrottleDelayMs = 200
)

# =============================================================================
# 1. 초기화 및 준비 단계
# =============================================================================

# 결과 폴더가 존재하는지 확인합니다. (-not (Test-Path ...))는 경로가 '없으면' 참이 됩니다.
if (-not (Test-Path $ResultRoot)) {
    # Write-Verbose는 -Verbose 옵션을 켰을 때만 보이는 상세 메시지를 출력합니다.
    Write-Verbose "Creating result directory: $ResultRoot"
    
    # New-Item은 새로운 파일이나 폴더를 만듭니다. 
    # -ItemType Directory는 폴더를 만든다는 뜻이며, -Force는 이미 존재해도 에러를 내지 않게 합니다.
    # | Out-Null 은 명령어의 실행 결과(생성된 폴더 정보)를 화면에 출력하지 않고 버립니다.
    New-Item -ItemType Directory -Path $ResultRoot -Force | Out-Null
}

# 2. 자격 증명 입력 (보안 문자열 사용)
try {
    # Read-Host는 사용자 입력을 받습니다.
    # -AsSecureString은 입력한 문자를 화면에 *로 표시하고, 메모리에 암호화하여 저장합니다.
    $nasPass = Read-Host -Prompt "Enter NAS password ($NasUser)" -AsSecureString
    
    # New-Object를 사용하여 PowerShell의 자격 증명(Credential) 객체를 생성합니다.
    # 이 객체는 나중에 net use 명령어 등에서 인증 정보로 사용됩니다.
    $cred = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $NasUser, $nasPass
}
catch {
    # try 블록 안에서 에러가 발생하면 catch 블록이 실행됩니다.
    # $_ 는 발생한 에러 정보를 담고 있는 변수입니다.
    Write-Error "Failed to create credential object: $_"
    # exit 1은 스크립트를 에러 상태(코드 1)로 종료합니다.
    exit 1
}

# 현재 날짜와 시간을 "년월일_시분초" 형식(예: 20240101_120000)으로 저장합니다. 파일명에 사용됩니다.
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"

# =============================================================================
# 3. 데이터 처리 단계
# =============================================================================

# 볼륨 목록 CSV 파일이 실제로 존재하는지 확인합니다.
if (-not (Test-Path $VolumeListPath)) {
    Write-Error "Volume list file not found: $VolumeListPath"
    exit 1
}

# Import-Csv는 CSV 파일을 읽어서 객체 배열로 변환합니다.
# $volumes 변수에는 CSV의 각 행이 하나씩 들어갑니다.
$volumes = Import-Csv -Path $VolumeListPath

# foreach 반복문을 시작합니다. $volumes 안의 각 항목($vol)에 대해 중괄호 안의 코드를 실행합니다.
foreach ($vol in $volumes) {
    # CSV의 'VolumeName' 컬럼 값을 변수에 저장합니다.
    $volumeName = $vol.VolumeName
    
    # [FIX] CSV의 'UNCPath' 컬럼 값을 변수에 저장합니다. (네트워크 경로, 예: \\server\share)
    $uncPath = $vol.UNCPath 
   
    # Write-Host는 화면에 텍스트를 출력합니다. -ForegroundColor로 색상을 지정할 수 있습니다.
    Write-Host "`n====================================" -ForegroundColor Yellow
    Write-Host "Volume Name: $volumeName"
    Write-Host "UNC Path:    $uncPath"
    Write-Host "=====================================" -ForegroundColor Yellow

    # Join-Path는 두 경로를 안전하게 합쳐줍니다. 예: C:\Result + Volume1 -> C:\Result\Volume1
    $volumeResultRoot = Join-Path $ResultRoot $volumeName
    
    # 해당 볼륨의 결과 폴더가 없으면 생성합니다.
    if (-not (Test-Path $volumeResultRoot)) {
        New-Item -ItemType Directory -Path $volumeResultRoot -Force | Out-Null
    }

    try {
        # =====================================================================
        # 네트워크 드라이브 연결
        # =====================================================================
        
        # 만약 $MountDriveLetter(Z:)가 이미 사용 중이라면 연결을 끊습니다.
        if (Test-Path $MountDriveLetter) {
            Write-Verbose "Disconnecting existing drive $MountDriveLetter..."
            # net use /delete /y 명령어로 드라이브 연결을 강제로 해제합니다.
            net use $MountDriveLetter /delete /y | Out-Null
        }

        # net use 명령어로 UNC 경로를 Z: 드라이브에 연결합니다.
        # $cred.GetNetworkCredential().Password는 암호화된 비밀번호를 잠시 평문으로 복호화하여 명령어에 전달합니다.
        Write-Host "Connecting to $uncPath as $NasUser..." -ForegroundColor Gray
        $netUseArgs = "$MountDriveLetter", "$uncPath", "/user:$NasUser", "$($cred.GetNetworkCredential().Password)"
        
        # 2>$null 은 에러 메시지를 화면에 출력하지 않겠다는 뜻입니다.
        net use $netUseArgs 2>$null | Out-Null
        
        # 드라이브 연결이 제대로 되었는지 확인합니다.
        if (-not (Test-Path $MountDriveLetter)) {
            # throw는 강제로 에러를 발생시켜 catch 블록으로 이동하게 합니다.
            throw "Failed to map drive $MountDriveLetter to $uncPath"
        }
        
        # 연결 안정화를 위해 잠시 대기합니다.
        Start-Sleep -Seconds 3

        # =====================================================================
        # 폴더 및 파일 스캔
        # =====================================================================

        # Get-ChildItem으로 최상위 폴더 목록을 가져옵니다. 
        # -Directory는 파일은 제외하고 폴더만 가져오라는 뜻입니다.
        # -ErrorAction Stop은 에러 발생 시 즉시 중단하고 catch 블록으로 가라는 뜻입니다.
        $topFolder = Get-ChildItem -Path $MountDriveLetter -Directory -ErrorAction Stop
    
        foreach ($folder in $topFolder) {
            $folderName = $folder.Name
            $folderPath = $folder.FullName # 전체 경로

            Write-Host "Folder Scan: $folderName" -ForegroundColor Cyan

            # [OPTIMIZATION] System.Collections.Generic.List는 일반 배열(@())보다
            # 항목을 추가(.Add)할 때 속도가 훨씬 빠릅니다. 대량의 파일 처리를 위해 사용합니다.
            $results = [System.Collections.Generic.List[PSCustomObject]]::new()
            
            $processedCount = 0 # 처리된 파일 수
            $errorCount = 0     # 에러 발생 수

            # 결과 파일 이름을 지정합니다. 예: 폴더명_20240101_120000.csv
            $outputFile = Join-Path $volumeResultRoot "${folderName}_${timestamp}.csv"

            try {
                # [핵심 로직] 하위 파일 재귀 검색
                # -Recurse: 하위 폴더까지 모두 검색합니다.
                # -File: 폴더는 제외하고 파일만 찾습니다.
                # ForEach-Object { ... }: 찾은 각 파일($_)에 대해 블록을 실행합니다.
                Get-ChildItem -Path $folderPath -Recurse -File -ErrorAction SilentlyContinue |
                ForEach-Object {
                    try {
                        # 안전 장치: 파일이 맞는지 한번 더 확인 (이미 -File 옵션을 썼지만)
                        if (-not $_.PSIsContainer) {
                            $processedCount++
                            if ($ThrottleBatchSize -gt 0 -and ($processedCount % $ThrottleBatchSize) -eq 0) {
                                Start-Sleep -Milliseconds $ThrottleDelayMs
                            }
                            
                            # [PSCustomObject]는 사용자가 정의한 속성을 가진 객체를 만듭니다.
                            # 나중에 이 객체들이 모여서 CSV의 각 행이 됩니다.
                            $obj = [PSCustomObject]@{ 
                                VolumeName   = $volumeName
                                FolderName   = $folderName
                                FileName     = $_.Name
                                LastModified = $_.LastWriteTime # 파일 수정 시간
                                FilePath     = $_.FullName      # 파일 전체 경로
                                Status       = "Success"
                                ErrorMessage = ""
                            }
                            # 리스트에 객체를 추가합니다.
                            $results.Add($obj)
                        }
                    }
                    catch {
                        # 개별 파일 처리 중 에러가 나면 여기서 잡습니다 (예: 권한 문제 등)
                        $errorCount++
                        $errObj = [PSCustomObject]@{ 
                            VolumeName   = $volumeName
                            FolderName   = $folderName
                            FileName     = $_.Name
                            LastModified = $_.LastWriteTime
                            FilePath     = $_.FullName
                            Status       = "Error"
                            ErrorMessage = $_.Exception.Message
                        }
                        $results.Add($errObj)
                    }
                }
            }
            catch {
                # 특정 폴더 접근 자체가 실패했을 때 실행됩니다.
                $critErrObj = [PSCustomObject]@{ 
                    VolumeName   = $volumeName
                    FolderName   = $folderName
                    FileName     = ""
                    LastModified = ""
                    FilePath     = $folderPath
                    Status       = "FOLDER_ACCESS_ERROR"
                    ErrorMessage = $_.Exception.Message
                }
                $results.Add($critErrObj)
                Write-Warning "Folder access error: $($_.Exception.Message)"
            }

            # =================================================================
            # 결과 저장
            # =================================================================
            
            # 수집된 결과가 1개라도 있으면 CSV로 저장합니다.
            if ($results.Count -gt 0) {
                # Export-Csv: 객체들을 CSV 파일로 내보냅니다.
                # -NoTypeInformation: CSV 파일 첫 줄에 타입 정보를 넣지 않습니다.
                # -Encoding UTF8: 한글 깨짐 방지를 위해 UTF8 인코딩을 사용합니다.
                $results |
                    Select-Object VolumeName, FolderName, FileName, LastModified, FilePath, Status, ErrorMessage |
                    Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 -Force
            }
            
            Write-Host "✔ Completed | Processed: $processedCount, Errors: $errorCount" -ForegroundColor Green
        }
    }
    catch {
        # 볼륨 연결이나 최상위 폴더 조회 실패 시 실행됩니다.
        Write-Error "Volume access error for $volumeName ($uncPath): $_"
    }
    finally {
        # =====================================================================
        # 정리 단계 (Cleanup)
        # =====================================================================
        # finally 블록은 try/catch 성공 여부와 상관없이 무조건 마지막에 실행됩니다.
        # 드라이브 연결을 안전하게 해제하기 위해 사용합니다.
        
        if (Test-Path $MountDriveLetter) {
            net use $MountDriveLetter /delete /y | Out-Null
            Write-Host "Drive $MountDriveLetter disconnected." -ForegroundColor Green
            # 너무 빨리 재연결하면 오류가 날 수 있으므로 잠시 대기합니다.
            Start-Sleep -Seconds $WaitSeconds
        }
    }
}

Write-Host "`n====================================" -ForegroundColor Yellow
Write-Host " All Volume Scans Completed"
Write-Host " Result Path: $ResultRoot"
Write-Host "====================================" -ForegroundColor Yellow
