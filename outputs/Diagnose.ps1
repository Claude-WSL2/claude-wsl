param(
    [string]$Root,               # Project folder. Found automatically when omitted
    [string]$Near,               # Where the single-file version was started from
    [string]$OutputDirectory,    # Downloads when omitted
    [switch]$Start, [switch]$NoStart, # Legacy switches, neither starts WSL
    [switch]$NoOpen,             # Do not open the finished file
    [switch]$DefineOnly          # Only define the functions, for the tests
)

# Dot-source so -DefineOnly still exposes the probes to the caller.
. (Join-Path $PSScriptRoot '../modules/diagnostics/windows/Diagnose.ps1') @PSBoundParameters
