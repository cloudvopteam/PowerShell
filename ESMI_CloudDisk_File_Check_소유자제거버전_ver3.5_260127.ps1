# =======================================================
# NAS Volume Mount → File Scan → Unmount Script
# Version: 2026-01-27
# =======================================================

$volumeListPath = "C:\temp\CommandFiles\CloudDisk_File_Check\CloudDisk_List.csv"
$resultRoot     = "C:\temp\CommandFiles\CloudDisk_File_Check\Results"
$driveLetter    = "Z:"
$waitSeconds    = 15

# 버퍼 사이즈
$bufferSize = 1000

# 결과 폴더 생성
if (-not (Test-Path $resultRoot)) {
    New-Item -ItemType Directory -Path $resultRoot -Force | Out-Null
}

# NAS 계정 정보
$nasUser = "vdi\esmi_adm"
$nasPass = Read-Host "NAS 계정 패스워드 입력" -AsSecureString
$cred    = New-Object System.Management.Automation.PSCredential ($nasUser, $nasPass)

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"

# Summary CSV
$summaryFile        = Join-Path $resultRoot "Summary_${timestamp}.csv"
$summaryInitialized = $false

# Volume 목록 로드
$volumes = Import-Csv $volumeListPath

foreach ($vol in $volumes) {

    $volumeStart = Get-Date
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    $volumeNameRaw = $vol.VolumeName
    $uncPath       = $vol.UNCPath

    $safeVolumeName = $volumeNameRaw -replace '[\\/:*?"<>|]', '_'

    Write-Host "`n=========================" -ForegroundColor Yellow
    Write-Host "▶ Volume 처리 시작: $volumeNameRaw" -ForegroundColor Yellow
    Write-Host "UNC 경로: $uncPath" -ForegroundColor Yellow
    Write-Host "=========================" -ForegroundColor Yellow

    $processedCount = 0
    $errorCount     = 0

    $volumeStatus   = "OK"
    $volumeErrorMsg = ""

    $buffer = New-Object System.Collections.Generic.List[object]
    $csvInitialized = $false

    $outputFile = Join-Path $resultRoot "${safeVolumeName}_${timestamp}.csv"

    try {
        # 기존 매핑 제거
        if (Test-Path $driveLetter) {
            net use $driveLetter /delete /y | Out-Null
        }

        # Volume 마운트
        net use $driveLetter $uncPath /user:$nasUser ($cred.GetNetworkCredential().Password) | Out-Null
        Start-Sleep -Seconds 3

        if (-not (Test-Path "$driveLetter\")) {
            $volumeStatus = "MOUNT_FAIL"
            throw "드라이브 마운트 실패: $uncPath"
        }

        Write-Host "▶ 전체 파일 스캔 시작" -ForegroundColor Cyan

        Get-ChildItem -Path "$driveLetter\" -File -Recurse -Force -ErrorAction SilentlyContinue |
        ForEach-Object {

            $item = $_
            $processedCount++

            # 🔹 100,000개마다 진행상황 출력
            if ($processedCount % 100000 -eq 0) {
            Write-Host "  처리 중: $processedCount 파일..." -ForegroundColor DarkCyan
            }

            $fullPath = $item.FullName
            $prefix   = "$driveLetter\"
            $relativePath = if ($fullPath.StartsWith($prefix)) {
                $fullPath.Substring($prefix.Length)
            } else {
                $fullPath
            }

            $idx = $relativePath.IndexOf('\')
            $topFolder = if ($idx -ge 0) { $relativePath.Substring(0, $idx) } else { "" }

            $buffer.Add([PSCustomObject]@{
                VolumeName   = $volumeNameRaw
                FolderName   = $topFolder
                FileName     = $item.Name
                LastModified = $item.LastWriteTime
                FilePath     = $item.FullName
                Size         = $item.Length
                Status       = "OK"
                ErrorMessage = ""
            })

            # 버퍼 Flush
            if ($buffer.Count -ge $bufferSize) {
                if (-not $csvInitialized) {
                    $buffer |
                        Select-Object VolumeName, FolderName, FileName, LastModified, FilePath, Size, Status, ErrorMessage |
                        Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 -Force
                    $csvInitialized = $true
                }
                else {
                    $buffer |
                        Select-Object VolumeName, FolderName, FileName, LastModified, FilePath, Size, Status, ErrorMessage |
                        Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 -Append
                }
                $buffer.Clear()
            }
        }
    }
    catch {
        if ($volumeStatus -ne "MOUNT_FAIL") {
            $volumeStatus = "ERROR"
        }
        $volumeErrorMsg = $_.Exception.Message
        Write-Host "❌ 오류 발생: $volumeErrorMsg" -ForegroundColor Red
    }
    finally {
        # 남은 버퍼 Flush
        if ($buffer.Count -gt 0) {
            if (-not $csvInitialized) {
                $buffer |
                    Select-Object VolumeName, FolderName, FileName, LastModified, FilePath, Size, Status, ErrorMessage |
                    Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 -Force
                $csvInitialized = $true
            }
            else {
                $buffer |
                    Select-Object VolumeName, FolderName, FileName, LastModified, FilePath, Size, Status, ErrorMessage |
                    Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 -Append
            }
            $buffer.Clear()
        }

        net use $driveLetter /delete /y | Out-Null
        Start-Sleep -Seconds $waitSeconds

        $sw.Stop()
        $volumeEnd = Get-Date
        $durationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

        $summaryRow = [PSCustomObject]@{
            CloudDiskName   = $volumeNameRaw
            UNCPath         = $uncPath
            ResultCsv       = $outputFile
            ResultCsvExists = (Test-Path $outputFile)
            FileCount       = $processedCount
            AclErrorCount   = 0
            StartTime       = $volumeStart
            EndTime         = $volumeEnd
            DurationSeconds = $durationSeconds
            Status          = $volumeStatus
            ErrorMessage    = $volumeErrorMsg
        }

        if (-not $summaryInitialized) {
            $summaryRow |
                Export-Csv -Path $summaryFile -NoTypeInformation -Encoding UTF8 -Force
            $summaryInitialized = $true
        }
        else {
            $summaryRow |
                Export-Csv -Path $summaryFile -NoTypeInformation -Encoding UTF8 -Append
        }

        Write-Host "✔ 완료 | 파일: $processedCount / 소요: ${durationSeconds}초" -ForegroundColor Green
        Write-Host "■ 결과 파일: $outputFile" -ForegroundColor Green
    }
}

Write-Host "`n=========================" -ForegroundColor Green
Write-Host "모든 Volume 파일 스캔 완료" -ForegroundColor Green
Write-Host "결과 경로: $resultRoot" -ForegroundColor Green
Write-Host "Summary 파일: $summaryFile" -ForegroundColor Green
Write-Host "=========================" -ForegroundColor Green
