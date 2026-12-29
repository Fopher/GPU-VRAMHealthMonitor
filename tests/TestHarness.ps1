# TestHarness.ps1 - zero-dependency unit test helpers for PS 5.1 and PS 7+.
# Pure ASCII.

$script:GvhTestPassed = 0
$script:GvhTestFailed = 0
$script:GvhCurrentDescribe = ''

function Reset-GvhTestCounters {
    $script:GvhTestPassed = 0
    $script:GvhTestFailed = 0
    $script:GvhCurrentDescribe = ''
}

function Describe {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    $script:GvhCurrentDescribe = $Name
    Write-Output ('')
    Write-Output ('[SUITE] ' + $Name)
    & $Body
}

function It {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    try {
        & $Body
        $script:GvhTestPassed++
        Write-Output ('  [PASS] ' + $Name)
    } catch {
        $script:GvhTestFailed++
        Write-Output ('  [FAIL] ' + $script:GvhCurrentDescribe + ' :: ' + $Name + ' -> ' + $_.Exception.Message)
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -ne $Actual) {
        $detail = "Expected '$Expected' but got '$Actual'."
        if ($Message) { $detail = $Message + ' ' + $detail }
        throw $detail
    }
}

function Assert-True {
    param($Condition, [string]$Message = 'Expected condition to be true.')
    if (-not [bool]$Condition) {
        throw $Message
    }
}

function Assert-False {
    param($Condition, [string]$Message = 'Expected condition to be false.')
    if ([bool]$Condition) {
        throw $Message
    }
}

function Assert-Null {
    param($Value, [string]$Message = '')
    if ($null -ne $Value) {
        $detail = "Expected null but got '$Value'."
        if ($Message) { $detail = $Message + ' ' + $detail }
        throw $detail
    }
}

function Assert-NotNull {
    param($Value, [string]$Message = 'Expected value to be non-null.')
    if ($null -eq $Value) {
        throw $Message
    }
}

function Assert-Contains {
    param([string]$Text, [string]$Substring, [string]$Message = '')
    if ($null -eq $Text -or $Text.IndexOf($Substring, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
        $detail = "Expected '$Text' to contain '$Substring'."
        if ($Message) { $detail = $Message + ' ' + $detail }
        throw $detail
    }
}

function Assert-Throws {
    param([Parameter(Mandatory = $true)][scriptblock]$ScriptBlock, [string]$Message = 'Expected script block to throw.')
    $didThrow = $false
    try {
        & $ScriptBlock | Out-Null
    } catch {
        $didThrow = $true
    }
    if (-not $didThrow) {
        throw $Message
    }
}
