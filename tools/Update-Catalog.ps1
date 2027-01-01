param(
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot),
    [string]$PrivateKeyXml = $env:CATALOG_PRIVATE_KEY,
    [switch]$DryRun,
    [string[]]$ProbeOnly = @(),
    [switch]$ValidateSourceOnly
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$ProbeOnly=@($ProbeOnly|ForEach-Object{$_ -split ','}|Where-Object{$_ -ne ''})
$script:Summary=[System.Collections.Generic.List[string]]::new()
$script:UtcNow=[DateTime]::UtcNow

function Add-Summary([string]$Line){
    $script:Summary.Add($Line)
    Write-Host $Line
}

function Write-PipelineSummary {
    $path=Join-Path $RepoRoot 'pipeline-summary.md'
    $text=($script:Summary -join "`n")+"`n"
    [IO.File]::WriteAllText($path,$text,[Text.UTF8Encoding]::new($false))
}

function Get-Prop($Object,[string]$Name){
    if($null -eq $Object){ return $null }
    $property=$Object.PSObject.Properties[$Name]
    if($null -eq $property){ return $null }
    return $property.Value
}

function Get-HttpText([string]$Url,[int]$TimeoutSec=25){
    for($attempt=1;$attempt -le 3;$attempt++){
        try{
            $response=Invoke-WebRequest -Uri $Url -TimeoutSec $TimeoutSec -UseBasicParsing -Headers @{'User-Agent'='AIMWALL-CatalogBot/1.0';Accept='application/json,*/*'} -ErrorAction Stop
            if([int]$response.StatusCode -ne 200){ return $null }
            if($response.RawContentLength -gt 4MB){ return $null }
            return [string]$response.Content
        }catch{
            $status=$null
            try{
                if($null -ne $_.Exception.Response -and $null -ne $_.Exception.Response.StatusCode){ $status=[int]$_.Exception.Response.StatusCode }
            }catch{}
            if($status -ge 400 -and $status -lt 500 -and $status -ne 408 -and $status -ne 429){ return $null }
            if($attempt -lt 3){ Start-Sleep -Seconds $attempt }
        }
    }
    return $null
}

function ConvertFrom-JsonLenient([string]$Text){
    try{
        return $Text|ConvertFrom-Json -ErrorAction Stop
    }catch{
        if($_.Exception.Message -notmatch 'duplicated keys'){ throw }
    }
    $normalizer=Join-Path $PSScriptRoot 'normalize-json.py'
    if(-not(Test-Path -LiteralPath $normalizer -PathType Leaf)){ throw 'Falta tools/normalize-json.py para leer el volcado oficial.' }
    $stem=Join-Path ([IO.Path]::GetTempPath()) ('aimwall-json-'+[Guid]::NewGuid().ToString('N'))
    $inputPath=$stem+'.input.json';$outputPath=$stem+'.output.json'
    try{
        [IO.File]::WriteAllText($inputPath,$Text,[Text.UTF8Encoding]::new($false))
        $info=New-Object Diagnostics.ProcessStartInfo
        $info.FileName='python'
        $info.Arguments="`"$normalizer`" `"$inputPath`" `"$outputPath`""
        $info.UseShellExecute=$false
        $info.CreateNoWindow=$true
        $info.RedirectStandardError=$true
        $process=[Diagnostics.Process]::Start($info)
        $errorText=$process.StandardError.ReadToEnd()
        $process.WaitForExit()
        if($process.ExitCode -ne 0){ throw "No se pudo normalizar el JSON oficial: $errorText" }
        return [IO.File]::ReadAllText($outputPath,[Text.Encoding]::UTF8)|ConvertFrom-Json -ErrorAction Stop
    }finally{
        foreach($file in @($inputPath,$outputPath)){ if([IO.File]::Exists($file)){[IO.File]::Delete($file)} }
    }
}

# Los 26 campos que exige OffsetCache.Validate. La lista se mantiene aqui para
# que el pipeline publico pueda decidir si un volcado oficial ya es completo.
$AllRequired=@(
    'BasePart/LocalTransparencyModifier','BasePart/Primitive','BasePart/Transparency',
    'Camera/Position','DataModel/GameId','DataModel/PlaceId','DataModel/Workspace',
    'FakeDataModel/Pointer','FakeDataModel/RealDataModel','Humanoid/Health',
    'Instance/ChildrenEnd','Instance/ChildrenStart','Instance/ClassDescriptor',
    'Instance/ClassName','Instance/Name','Instance/NameContainer','Instance/Parent',
    'Player/LocalPlayer','Player/ModelInstance','Player/UserId','Primitive/Position',
    'Primitive/Rotation','Primitive/Size','VisualEngine/Pointer',
    'VisualEngine/ViewMatrix','Workspace/CurrentCamera'
)
# Unicos campos internos que este pipeline sabe corroborar y aportar. Si una
# build omite otro campo obligatorio distinto, se deja pendiente para revision.
$SupportedRequired=@(
    'VisualEngine/Pointer','VisualEngine/ViewMatrix','DataModel/Workspace',
    'Humanoid/Health','Player/ModelInstance','Player/UserId'
)
# Campos internos que necesita la calibración local de Vuelo/Speed. Se
# publican como complemento opcional: si no hay una línea base verificada y
# las fuentes no coinciden, el perfil de lectura se publica igual y el
# movimiento queda deshabilitado hasta verificarlo.
$MovementFields=@(
    'Humanoid/FloorMaterial','Humanoid/HumanoidState','Humanoid/HumanoidStateID',
    'Humanoid/Walkspeed','Humanoid/HumanoidRootPart','Humanoid/SeatPart',
    'Model/PrimaryPart','Primitive/Flags','Primitive/AssemblyLinearVelocity',
    'PrimitiveFlags/Anchored'
)
$MovementBaselineVersion='version-52ce6b53b208434f'
$MovementBaseline=@{
    'Humanoid/FloorMaterial'=376;'Humanoid/HumanoidState'=2216;'Humanoid/HumanoidStateID'=32;
    'Humanoid/Walkspeed'=456;'Humanoid/HumanoidRootPart'=1472;'Humanoid/SeatPart'=240;
    'Model/PrimaryPart'=600;'Primitive/Flags'=446;'Primitive/AssemblyLinearVelocity'=224;
    'PrimitiveFlags/Anchored'=1
}
# Valores medidos en vivo que corrigen una fuente que quedó desactualizada para
# una build concreta. En 0.751.0.7511608 los personajes que se mueven tienen
# flags 217/220/222: el único bit que permanece en 0 es el bit 5 (máscara 32).
# Las máscaras 1 (getvexor/dems/justvalkz) y 2 (RbxDumperV3) bloqueaban
# personajes activos.
$MovementFieldOverrides=@{
    'version-dad5a61e875c45b3'=@{ 'PrimitiveFlags/Anchored'=32 }
}
$OptionalWanted=@('Player/Team')
$Wanted=@($SupportedRequired)+@($OptionalWanted)+@($MovementFields)

function Get-MissingRequired($Offsets){
    $missing=@()
    foreach($pair in $AllRequired){
        $parts=$pair.Split('/',2);$group=Get-Prop $Offsets $parts[0]
        if($null -eq $group){ $missing+=$pair;continue }
        $value=Get-Prop $group $parts[1]
        if($null -eq $value -or -not($value -is [int] -or $value -is [long])){ $missing+=$pair;continue }
        if([long]$value -eq 0 -and $pair -ne 'Instance/Name'){ $missing+=$pair }
    }
    return $missing
}

function Select-WantedFields($Offsets){
    $fields=@{}
    $aliases=@{
        'Humanoid/Walkspeed'=@('Humanoid/WalkSpeed');
        'Player/ModelInstance'=@('Player/Character')
    }
    foreach($pair in $Wanted){
        $candidates=@($pair)
        if($aliases.ContainsKey($pair)){ $candidates+=@($aliases[$pair]) }
        foreach($candidatePair in $candidates){
            $parts=$candidatePair.Split('/',2);$group=Get-Prop $Offsets $parts[0]
            if($null -eq $group){continue}
            $value=Get-Prop $group $parts[1]
            if($null -eq $value -or -not($value -is [int] -or $value -is [long])){continue}
            $number=[long]$value
            if($number -le 0 -or $number -gt [uint32]::MaxValue){continue}
            $fields[$pair]=$number
            break
        }
    }
    return $fields
}

$script:Candidates=@{}
$script:SourceStatus=[ordered]@{}
$script:HealthDisplayDistances=@{}
$script:SourceOrder=@('getvexor','heliyyn','dems','rbxdumperv3','justvalkz')
$script:PublishedProfiles=@{}
$script:PublishedOrder=@()
$script:BaselineSnapshotCache=@{}
$script:CurrentTargetVersion=$null

function Get-HealthDisplayDistance($Offsets){
    $value=Get-Prop (Get-Prop $Offsets 'Humanoid') 'HealthDisplayDistance'
    if($value -is [int] -or $value -is [long]){
        $number=[long]$value
        if($number -gt 0 -and $number -le [uint32]::MaxValue){ return $number }
    }
    return $null
}

function Get-VexorCandidates([string]$Version){
    $url="https://getvexor.fyi/$Version/offsets.json"
    $text=Get-HttpText $url
    if($null -eq $text){ $script:SourceStatus['getvexor']='sin respuesta';return }
    try{ $doc=$text|ConvertFrom-Json -ErrorAction Stop }catch{ $script:SourceStatus['getvexor']='JSON invalido';return }
    if((Get-Prop $doc 'Roblox Version') -ne $Version){ $script:SourceStatus['getvexor']='identidad distinta';return }
    $vexorOffsets=Get-Prop $doc 'Offsets'
    $healthDisplayDistance=Get-HealthDisplayDistance $vexorOffsets
    if($null -ne $healthDisplayDistance){ $script:HealthDisplayDistances['getvexor']=$healthDisplayDistance }
    $fields=Select-WantedFields $vexorOffsets
    $script:Candidates['getvexor']=$fields
    $script:SourceStatus['getvexor']="OK ($($fields.Count) campos utiles)"
}

function Get-HeliyynCandidates([string]$Version){
    $urls=@(
        "https://raw.githubusercontent.com/guest-king/heliynn.github.io/main/$Version/offsets.json",
        "https://raw.githubusercontent.com/guest-king/heliynn.github.io/main/predumps/$Version/$Version/Offsets.json"
    )
    foreach($url in $urls){
        $text=Get-HttpText $url
        if($null -eq $text){continue}
        try{ $doc=ConvertFrom-JsonLenient $text }catch{continue}
        if((Get-Prop $doc 'Roblox Version') -ne $Version){continue}
        $offsets=Get-Prop $doc 'Offsets'
        $fields=Select-WantedFields $offsets
        if($fields.Count -eq 0){continue}
        $healthDisplayDistance=Get-HealthDisplayDistance $offsets
        if($null -ne $healthDisplayDistance){ $script:HealthDisplayDistances['heliyyn']=$healthDisplayDistance }
        $script:Candidates['heliyyn']=$fields
        $script:SourceStatus['heliyyn']="OK ($($fields.Count) campos utiles)"
        return
    }
    $script:SourceStatus['heliyyn']='sin volcado para esta build'
}

function Get-DemsCandidates([string]$Version){
    $url="https://raw.githubusercontent.com/svanidzedeme57-max/dems-offsets/main/versions/$Version/bundle.json"
    $text=Get-HttpText $url
    if($null -eq $text){ $script:SourceStatus['dems']='sin respuesta';return }
    try{ $doc=$text|ConvertFrom-Json -ErrorAction Stop }catch{ $script:SourceStatus['dems']='JSON invalido';return }
    if((Get-Prop $doc 'version') -ne $Version){ $script:SourceStatus['dems']='identidad distinta';return }
    $flat=Get-Prop (Get-Prop $doc 'cheats') 'offsets'
    $fields=@{}
    foreach($pair in $Wanted){
        $key=$pair.Replace('/','.')
        $value=Get-Prop $flat $key
        if($null -eq $value -and $pair -eq 'Humanoid/Walkspeed'){ $value=Get-Prop $flat 'Humanoid.WalkSpeed' }
        if($null -eq $value -or -not($value -is [int] -or $value -is [long])){continue}
        $number=[long]$value
        if($number -gt 0 -and $number -le [uint32]::MaxValue){ $fields[$pair]=$number }
    }
    $script:Candidates['dems']=$fields
    $script:SourceStatus['dems']="OK ($($fields.Count) campos utiles)"
}

function Get-RbxDumperCandidates([string]$Version){
    $url="https://raw.githubusercontent.com/ujjal-saha/RbxDumperV3/main/$Version/Offsets.json"
    $text=Get-HttpText $url
    if($null -eq $text){ $script:SourceStatus['rbxdumperv3']='sin volcado para esta build';return }
    try{ $doc=$text|ConvertFrom-Json -ErrorAction Stop }catch{ $script:SourceStatus['rbxdumperv3']='JSON invalido';return }
    if((Get-Prop $doc 'Roblox Version') -ne $Version){ $script:SourceStatus['rbxdumperv3']='identidad distinta';return }
    $offsets=Get-Prop $doc 'Offsets'
    $fields=Select-WantedFields $offsets
    if($fields.Count -eq 0){ $script:SourceStatus['rbxdumperv3']='sin campos utiles';return }
    $healthDisplayDistance=Get-HealthDisplayDistance $offsets
    if($null -ne $healthDisplayDistance){ $script:HealthDisplayDistances['rbxdumperv3']=$healthDisplayDistance }
    $script:Candidates['rbxdumperv3']=$fields
    $script:SourceStatus['rbxdumperv3']="OK ($($fields.Count) campos utiles)"
}

function Get-JustValkzCandidates([string]$Version){
    $url="https://raw.githubusercontent.com/JustValkz/Offsets/main/$Version/offsets.json"
    $text=Get-HttpText $url
    if($null -eq $text){ $script:SourceStatus['justvalkz']='sin volcado para esta build';return }
    try{ $doc=$text|ConvertFrom-Json -ErrorAction Stop }catch{ $script:SourceStatus['justvalkz']='JSON invalido';return }
    $metadata=Get-Prop $doc 'metadata'
    if((Get-Prop $metadata 'roblox_version') -ne $Version){ $script:SourceStatus['justvalkz']='identidad distinta';return }
    $offsets=Get-Prop $doc 'offsets'
    $fields=Select-WantedFields $offsets
    if(-not $fields.ContainsKey('Player/ModelInstance')){
        # JustValkz publica el mismo offset como Player.Character.
        $character=Get-Prop (Get-Prop $offsets 'Player') 'Character'
        if($character -is [int] -or $character -is [long]){
            $number=[long]$character
            if($number -gt 0 -and $number -le [uint32]::MaxValue){ $fields['Player/ModelInstance']=$number }
        }
    }
    if($fields.Count -eq 0){ $script:SourceStatus['justvalkz']='sin campos utiles';return }
    $healthDisplayDistance=Get-HealthDisplayDistance $offsets
    if($null -ne $healthDisplayDistance){ $script:HealthDisplayDistances['justvalkz']=$healthDisplayDistance }
    $script:Candidates['justvalkz']=$fields
    $script:SourceStatus['justvalkz']="OK ($($fields.Count) campos utiles)"
}

function Test-DemsMislabeledHealth {
    # dems ha publicado Humanoid/Health con el valor de HealthDisplayDistance
    # (0x17c en la build 0.751.0.7511608). Si coincide con el HealthDisplayDistance
    # de cualquier otra fuente y alguna fuente publica un Health distinto, se
    # descarta para no bloquear un falso desacuerdo.
    if(-not $script:Candidates.ContainsKey('dems')){ return $false }
    $dems=$script:Candidates['dems']
    if(-not $dems.ContainsKey('Humanoid/Health')){ return $false }
    $demsHealth=[long]$dems['Humanoid/Health']
    $distanceMatch=$false
    foreach($name in $script:HealthDisplayDistances.Keys){
        if($name -eq 'dems'){ continue }
        if([long]$script:HealthDisplayDistances[$name] -eq $demsHealth){ $distanceMatch=$true;break }
    }
    if(-not $distanceMatch){ return $false }
    foreach($name in $script:SourceOrder){
        if($name -eq 'dems'){ continue }
        if($script:Candidates.ContainsKey($name) -and $script:Candidates[$name].ContainsKey('Humanoid/Health')){
            if([long]$script:Candidates[$name]['Humanoid/Health'] -ne $demsHealth){ return $true }
        }
    }
    return $false
}

function Get-ConsensusEntries([string]$Pair){
    $entries=@()
    foreach($name in $script:SourceOrder){
        if($script:Candidates.ContainsKey($name) -and $script:Candidates[$name].ContainsKey($Pair)){
            if($name -eq 'dems' -and $Pair -eq 'Humanoid/Health' -and (Test-DemsMislabeledHealth)){ continue }
            $entries+=[pscustomobject]@{Source=$name;Value=[long]$script:Candidates[$name][$Pair]}
        }
    }
    return $entries
}

function Resolve-Consensus([string]$Pair){
    $entries=@(Get-ConsensusEntries $Pair)
    if($entries.Count -eq 0){
        return [pscustomobject]@{Resolved=$false;Value=0;Detail='sin valores publicados'}
    }
    $groups=@($entries|Group-Object Value|Sort-Object -Property @{Expression={$_.Count};Descending=$true},@{Expression={[long]$_.Name};Descending=$false})
    $top=$groups[0]
    $topSources=@($top.Group|ForEach-Object{$_.Source})
    $detail=($entries|ForEach-Object{"$($_.Source)=$($_.Value)"}) -join ', '
    $note=''
    if($Pair -eq 'Humanoid/Health' -and (Test-DemsMislabeledHealth)){
        $note=" · aviso: dems=$($script:Candidates['dems']['Humanoid/Health']) coincide con HealthDisplayDistance y se descarta"
    }
    $unique=($top.Count -ge 2 -and ($groups.Count -eq 1 -or $top.Count -gt $groups[1].Count))
    if($unique){
        return [pscustomobject]@{Resolved=$true;Value=[long]$top.Name;Detail="acuerdo $($top.Count) fuentes ($($topSources -join ', ')): $detail$note"}
    }
    # getvexor es la fuente primaria: si es la unica que publica el campo, se
    # acepta como fuente unica (p. ej. Player/UserId, que dems no publica).
    if($entries.Count -eq 1 -and $topSources[0] -eq 'getvexor'){
        return [pscustomobject]@{Resolved=$true;Value=[long]$top.Name;Detail="fuente unica (getvexor): $detail$note"}
    }
    return [pscustomobject]@{Resolved=$false;Value=0;Detail="sin consenso suficiente: $detail$note"}
}

function Get-SourceSnapshot([string]$Version){
    $savedCandidates=$script:Candidates
    $savedStatus=$script:SourceStatus
    $savedDistances=$script:HealthDisplayDistances
    try{
        $script:Candidates=@{}
        $script:SourceStatus=[ordered]@{}
        $script:HealthDisplayDistances=@{}
        Get-VexorCandidates $Version
        Get-HeliyynCandidates $Version
        Get-DemsCandidates $Version
        Get-RbxDumperCandidates $Version
        Get-JustValkzCandidates $Version
        return [pscustomobject]@{Candidates=$script:Candidates;Status=$script:SourceStatus;HealthDisplayDistances=$script:HealthDisplayDistances}
    }finally{
        $script:Candidates=$savedCandidates
        $script:SourceStatus=$savedStatus
        $script:HealthDisplayDistances=$savedDistances
    }
}

function Get-BaselineMovementProfile([string]$TargetVersion){
    for($i=$script:PublishedOrder.Count-1;$i -ge 0;$i--){
        $candidate=$script:PublishedOrder[$i]
        if([string]::Equals($candidate,$TargetVersion,[StringComparison]::OrdinalIgnoreCase)){ continue }
        $profile=$script:PublishedProfiles[$candidate.ToLowerInvariant()]
        if($null -eq $profile){ continue }
        $values=@{}
        $complete=$true
        foreach($pair in $MovementFields){
            $parts=$pair.Split('/',2)
            $value=Get-Prop (Get-Prop $profile $parts[0]) $parts[1]
            if($null -eq $value){ $complete=$false;break }
            $values[$pair]=[long]$value
        }
        if($complete){ return [pscustomobject]@{Version=$candidate;Values=$values} }
    }
    return [pscustomobject]@{Version=$MovementBaselineVersion;Values=$MovementBaseline}
}

function Get-BaselineSourceSnapshot([string]$Version){
    if(-not $script:BaselineSnapshotCache.ContainsKey($Version)){
        $script:BaselineSnapshotCache[$Version]=Get-SourceSnapshot $Version
    }
    return $script:BaselineSnapshotCache[$Version]
}

function Resolve-MovementField([string]$Pair){
    if($MovementFieldOverrides.ContainsKey($script:CurrentTargetVersion) -and $MovementFieldOverrides[$script:CurrentTargetVersion].ContainsKey($Pair)){
        $overrideValue=[long]$MovementFieldOverrides[$script:CurrentTargetVersion][$Pair]
        return [pscustomobject]@{Resolved=$true;Value=$overrideValue;Detail="valor verificado en vivo para esta build"}
    }
    $baseline=Get-BaselineMovementProfile $script:CurrentTargetVersion
    $baselineSnapshot=Get-BaselineSourceSnapshot $baseline.Version
    $compared=0
    $unchanged=$true
    $sourceDetails=@()
    foreach($name in $script:SourceOrder){
        $targetHas=$script:Candidates.ContainsKey($name) -and $script:Candidates[$name].ContainsKey($Pair)
        $baselineHas=$baselineSnapshot.Candidates.ContainsKey($name) -and $baselineSnapshot.Candidates[$name].ContainsKey($Pair)
        if($targetHas -and $baselineHas){
            $compared++
            $targetValue=[long]$script:Candidates[$name][$Pair]
            $baselineValue=[long]$baselineSnapshot.Candidates[$name][$Pair]
            $sourceDetails+="$name=$targetValue (base $baselineValue)"
            if($targetValue -ne $baselineValue){ $unchanged=$false }
        }
    }
    if($compared -gt 0 -and $unchanged -and $baseline.Values.ContainsKey($Pair)){
        $detail="layout sin cambios respecto de $($baseline.Version); se mantiene el valor verificado"
        if($sourceDetails.Count -gt 0){ $detail+=" ("+($sourceDetails -join ', ')+")" }
        return [pscustomobject]@{Resolved=$true;Value=[long]$baseline.Values[$Pair];Detail=$detail}
    }
    $fallback=Resolve-Consensus $Pair
    if($fallback.Resolved -and $fallback.Detail -like 'acuerdo *'){
        return [pscustomobject]@{Resolved=$true;Value=[long]$fallback.Value;Detail=("cambio de layout; "+$fallback.Detail)}
    }
    $reason='sin fuentes comparables con la linea base'
    if($compared -gt 0){ $reason='hay diferencias respecto de la linea base' }
    return [pscustomobject]@{Resolved=$false;Value=0;Detail="$reason; no se confirma $Pair (consenso: $($fallback.Detail))"}
}

function Get-ProfileValueMap($Profile){
    $map=@{}
    if($null -eq $Profile){ return $map }
    foreach($group in $Profile.PSObject.Properties){
        if($null -eq $group.Value){ continue }
        if($group.Value -is [pscustomobject]){
            foreach($field in $group.Value.PSObject.Properties){
                $map["$($group.Name)/$($field.Name)"]=[string]$field.Value
            }
        }else{
            $map[$group.Name]=[string]$group.Value
        }
    }
    return $map
}

function Test-ProfileEqual($Left,$Right){
    $a=Get-ProfileValueMap $Left
    $b=Get-ProfileValueMap $Right
    if($a.Count -ne $b.Count){ return $false }
    foreach($key in $a.Keys){
        if(-not $b.ContainsKey($key)){ return $false }
        if($a[$key] -ne $b[$key]){ return $false }
    }
    return $true
}

function Invoke-ValidateSourceDoc($SourceDoc){
    Add-Summary '# AIMWALL · validación previa de catalog-source.json'
    Add-Summary ''
    $failures=@()
    $profileCount=0
    $existingProfiles=@{}
    $script:PublishedProfiles=@{}
    $script:PublishedOrder=@()
    $script:BaselineSnapshotCache=@{}
    $script:CurrentTargetVersion=$null
    $catalogPath=Join-Path $RepoRoot 'catalog.json'
    if(Test-Path -LiteralPath $catalogPath -PathType Leaf){
        try{
            $envelopeDoc=Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8|ConvertFrom-Json
            $oldPayload=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$envelopeDoc.payload))|ConvertFrom-Json
            foreach($property in $oldPayload.profiles.PSObject.Properties){
                $existingProfiles[$property.Name]=$property.Value
                $script:PublishedProfiles[$property.Name.ToLowerInvariant()]=$property.Value
                $script:PublishedOrder+=@($property.Name)
            }
        }catch{
            $existingProfiles=@{}
        }
    }
    foreach($property in $SourceDoc.profiles.PSObject.Properties){
        $version=$property.Name
        $profileCount++
        if($version -notmatch '\Aversion-[0-9a-f]{16}\z'){
            $failures+="$($version): identificador con formato inesperado."
            continue
        }
        $entry=$property.Value
        if($null -eq $entry -or -not($entry -is [pscustomobject])){
            $failures+="$($version): perfil vacio o invalido."
            continue
        }
        $declared=@{}
        foreach($groupProp in $entry.PSObject.Properties){
            $groupName=$groupProp.Name
            if($null -eq $groupProp.Value -or -not($groupProp.Value -is [pscustomobject])){
                $failures+="$($version): el grupo $groupName no es un objeto."
                continue
            }
            foreach($fieldProp in $groupProp.Value.PSObject.Properties){
                $pair="$groupName/$($fieldProp.Name)"
                $value=$fieldProp.Value
                if($null -eq $value -or -not($value -is [int] -or $value -is [long])){
                    $failures+="$($version): $pair no es un entero."
                    continue
                }
                $number=[long]$value
                if($number -le 0 -or $number -gt [uint32]::MaxValue){
                    $failures+="$($version): $pair fuera de rango ($number)."
                    continue
                }
                $declared[$pair]=$number
            }
        }
        foreach($pair in $SupportedRequired){
            if(-not $declared.ContainsKey($pair)){ $failures+="$($version): falta el campo obligatorio $pair." }
        }
        if($existingProfiles.ContainsKey($version) -and (Test-ProfileEqual $entry $existingProfiles[$version])){
            Add-Summary "- $($version): ya publicado sin cambios; validación estructural correcta."
            continue
        }
        $script:CurrentTargetVersion=$version
        $script:Candidates=@{}
        $script:SourceStatus=[ordered]@{}
        $script:HealthDisplayDistances=@{}
        Get-VexorCandidates $version
        Get-HeliyynCandidates $version
        Get-DemsCandidates $version
        Get-RbxDumperCandidates $version
        Get-JustValkzCandidates $version
        $verified=0
        $unverified=@()
        foreach($pair in @($declared.Keys)){
            if($MovementFields -contains $pair){ $result=Resolve-MovementField $pair }
            else{ $result=Resolve-Consensus $pair }
            if($result.Resolved){
                $verified++
                if([long]$result.Value -ne [long]$declared[$pair]){
                    $failures+="$($version): $pair declarado $($declared[$pair]) pero las fuentes confirman $($result.Value) ($($result.Detail))."
                }
            }else{
                $entries=@(Get-ConsensusEntries $pair)
                if($entries.Count -gt 0){
                    $failures+="$($version): $pair no tiene consenso suficiente ($($result.Detail))."
                }else{
                    $unverified+=$pair
                }
            }
        }
        $sources=((@($script:SourceStatus.Keys)|ForEach-Object{"$_=$($script:SourceStatus[$_])"}) -join '; ')
        Add-Summary "- $($version): $verified campos contrastados contra las fuentes; $sources"
        if($unverified.Count -gt 0){
            Add-Summary ("  - aviso: sin datos en fuentes para "+($unverified -join ', ')+"; solo validación estructural.")
        }
    }
    if($failures.Count -gt 0){
        Add-Summary ''
        foreach($failure in $failures){ Add-Summary "- **ERROR** $failure" }
        throw 'catalog-source.json no paso la validacion; no se firmo ni publico nada.'
    }
    Add-Summary ''
    Add-Summary "- Validación correcta: $profileCount perfiles revisados. catalog-source.json puede firmarse."
}

function Get-OfficialProfile([string]$Version,[string]$Base){
    $url="$Base/$Version/json?pipeline=$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
    $text=Get-HttpText $url 35
    if($null -eq $text){ throw "rbxoffsets no devolvio el volcado oficial de $Version" }
    $doc=ConvertFrom-JsonLenient $text
    if((Get-Prop $doc 'Roblox Version') -ne $Version){ throw "El volcado oficial no identifica a $Version" }
    if($null -eq (Get-Prop $doc 'Offsets')){ throw "El volcado oficial de $Version no contiene Offsets" }
    return $doc
}

function New-RsaFromPrivateXml([string]$Xml){
    if([string]::IsNullOrWhiteSpace($Xml)){ throw 'Falta el secreto CATALOG_PRIVATE_KEY con la clave privada XML.' }
    if($Xml.Length -gt 16384){ throw 'La clave privada del secreto tiene un tamano inesperado.' }
    $rsa=New-Object Security.Cryptography.RSACryptoServiceProvider (New-Object Security.Cryptography.CspParameters 24)
    try{
        $rsa.PersistKeyInCsp=$false
        $rsa.FromXmlString($Xml.Trim())
        if($rsa.PublicOnly -or $rsa.KeySize -notin @(3072,4096)){ throw 'La clave del pipeline debe ser privada RSA de 3072 o 4096 bits.' }
        return $rsa
    }catch{
        $rsa.Dispose();throw
    }
}

function New-SignedEnvelope($Rsa,$Profiles,[int]$Revision,[string]$PublishedUtc){
    $payload=[ordered]@{schema=1;product='AIMWALL';revision=$Revision;published_utc=$PublishedUtc;profiles=$Profiles}
    $bytes=[Text.Encoding]::UTF8.GetBytes(($payload|ConvertTo-Json -Depth 12 -Compress))
    if($bytes.Length -gt 131072){ throw 'El contenido firmado supera el limite del cliente.' }
    $signature=$Rsa.SignData($bytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'))
    $envelope=[ordered]@{payload=[Convert]::ToBase64String($bytes);signature=[Convert]::ToBase64String($signature)}|ConvertTo-Json -Compress
    if([Text.Encoding]::UTF8.GetByteCount($envelope) -gt 262144){ throw 'El sobre firmado supera el limite del cliente.' }
    return $envelope
}

function Invoke-Git([string[]]$Arguments){
    # En Windows PowerShell un mensaje normal de git por stderr (por ejemplo
    # "To https://...") puede convertirse en error terminante si el script usa
    # ErrorActionPreference Stop. Se captura como texto y se devuelve el codigo.
    $previous=$ErrorActionPreference
    $ErrorActionPreference='Continue'
    try{
        $lines=@(& git @Arguments 2>&1)
        $exitCode=$LASTEXITCODE
    }finally{
        $ErrorActionPreference=$previous
    }
    foreach($line in $lines){ if($null -ne $line){ Write-Host ([string]$line) } }
    return $exitCode
}

function Invoke-Pipeline {
    $sourcePath=Join-Path $RepoRoot 'catalog-source.json'
    $catalogPath=Join-Path $RepoRoot 'catalog.json'
    $sourceDoc=Get-Content -LiteralPath $sourcePath -Raw -Encoding UTF8|ConvertFrom-Json
    if($sourceDoc.schema -ne 1 -or $sourceDoc.product -ne 'AIMWALL'){ throw 'catalog-source.json no tiene schema 1 / AIMWALL.' }
    if($ValidateSourceOnly){
        Invoke-ValidateSourceDoc $sourceDoc
        return
    }
    $envelopeDoc=Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8|ConvertFrom-Json
    $oldPayloadBytes=[Convert]::FromBase64String([string]$envelopeDoc.payload)
    $oldSignature=[Convert]::FromBase64String([string]$envelopeDoc.signature)
    $oldPayload=[Text.Encoding]::UTF8.GetString($oldPayloadBytes)|ConvertFrom-Json
    $currentRevision=[int]$oldPayload.revision
    $sourceProfiles=@{}
    foreach($property in $sourceDoc.profiles.PSObject.Properties){ $sourceProfiles[$property.Name.ToLowerInvariant()]=$property.Value }
    $publishedProfiles=@{}
    foreach($property in $oldPayload.profiles.PSObject.Properties){ $publishedProfiles[$property.Name.ToLowerInvariant()]=$property.Value }
    $script:PublishedProfiles=$publishedProfiles
    $script:PublishedOrder=@($oldPayload.profiles.PSObject.Properties | ForEach-Object { $_.Name })
    $script:BaselineSnapshotCache=@{}
    $script:CurrentTargetVersion=$null
    # La deteccion de builds nuevas se hace contra el catalogo FIRMADO. Si un
    # perfil quedo en catalog-source.json sin firmar, el pipeline no debe
    # saltearlo: lo vuelve a resolver por consenso y lo publica.
    $existing=$publishedProfiles
    $rsa=$null
    if(-not ($DryRun -and $ProbeOnly.Count -gt 0)){
        $rsa=New-RsaFromPrivateXml $PrivateKeyXml
        if($oldSignature.Length -ne $rsa.KeySize/8 -or -not $rsa.VerifyData($oldPayloadBytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'),$oldSignature)){
            throw 'La clave del pipeline no corresponde a la firma del catalogo publicado. No se modifico nada.'
        }
    }
    try{
        Add-Summary '# AIMWALL · pipeline del catálogo de compatibilidad'
        Add-Summary ''
        Add-Summary ("- Ejecución UTC: "+$script:UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"))
        foreach($key in $publishedProfiles.Keys){
            if(-not $sourceProfiles.ContainsKey($key)){
                throw "catalog-source.json no contiene el perfil firmado $key. No se modifico nada; reconcilie el archivo o use el flujo manual."
            }
            if(-not (Test-ProfileEqual $sourceProfiles[$key] $publishedProfiles[$key])){
                throw "catalog-source.json tiene cambios sin firmar en $key respecto del catalogo publicado. No se modifico nada; use manual_publish para cambios de perfiles ya firmados."
            }
        }
        $pendingSource=@($sourceProfiles.Keys | Where-Object { -not $publishedProfiles.ContainsKey($_) })
        Add-Summary ("- Catálogo actual: revisión $currentRevision con $($publishedProfiles.Count) versiones firmadas")
        if($pendingSource.Count -gt 0){
            Add-Summary ("- Perfiles en catalog-source.json pendientes de firma: "+($pendingSource -join ', '))
        }
        if($DryRun){ Add-Summary '- Modo: DryRun (no firma ni publica)' }

        $targets=@()
        if($ProbeOnly.Count -gt 0){
            $targets=@($ProbeOnly)
        }else{
            $indexText=Get-HttpText 'https://www.rbxoffsets.com/api/v1/windows/offsets'
            if($null -eq $indexText){ throw 'No se pudo consultar el indice de rbxoffsets.' }
            $index=$indexText|ConvertFrom-Json
            foreach($entry in @($index.versions)){
                $hash=[string]$entry.version
                if($existing.ContainsKey($hash.ToLowerInvariant())){ break }
                $targets+=$hash
            }
        }
        if($targets.Count -eq 0){
            Add-Summary ''
            Add-Summary 'Sin compilaciones nuevas pendientes en rbxoffsets. No hay cambios.'
            return
        }
        $newEntries=[ordered]@{}
        foreach($version in $targets){
            if($version -notmatch '\Aversion-[0-9a-f]{16}\z'){
                Add-Summary ''
                Add-Summary "## $version"
                Add-Summary '- Ignorada: identificador con formato inesperado.'
                continue
            }
            Add-Summary ''
            Add-Summary "## $version"
            $script:CurrentTargetVersion=$version
            $official=Get-OfficialProfile $version 'https://www.rbxoffsets.com/api/v1/windows/offsets'
            Add-Summary ("- Volcado oficial: "+[string](Get-Prop $official 'Dumper Version')+" · "+[string](Get-Prop $official 'Client Version'))
            $missing=@(Get-MissingRequired (Get-Prop $official 'Offsets'))
            if($missing.Count -eq 0){
                Add-Summary '- El volcado oficial ya contiene los 26 campos obligatorios. No necesita complemento del catálogo; AIMWALL la acepta automáticamente.'
                continue
            }
            Add-Summary ("- Campos obligatorios ausentes en el oficial: "+($missing -join ', '))
            $unsupported=@($missing|Where-Object{$SupportedRequired -notcontains $_})
            if($unsupported.Count -gt 0){
                Add-Summary ("- PENDIENTE: el pipeline no sabe corroborar estos campos: "+($unsupported -join ', '))
                Write-Host "::warning title=Catalogo pendiente::$version omite campos no soportados por el pipeline"
                continue
            }
            $script:Candidates=@{}
            $script:SourceStatus=[ordered]@{}
            $script:HealthDisplayDistances=@{}
            Get-VexorCandidates $version
            Get-HeliyynCandidates $version
            Get-DemsCandidates $version
            Get-RbxDumperCandidates $version
            Get-JustValkzCandidates $version
            Add-Summary ("- Fuentes consultadas: "+((@($script:SourceStatus.Keys)|ForEach-Object{"$_=$($script:SourceStatus[$_])"}) -join '; '))
            $resolved=@{}
            $allRequiredResolved=$true
            foreach($pair in $SupportedRequired){
                $result=Resolve-Consensus $pair
                if($result.Resolved){
                    $resolved[$pair]=[long]$result.Value
                    Add-Summary ("  - CONFIRMADO $pair = $($result.Value) · $($result.Detail)")
                }else{
                    $allRequiredResolved=$false
                    Add-Summary ("  - FALTA CONFIRMAR $pair · $($result.Detail)")
                }
            }
            foreach($pair in $OptionalWanted){
                $result=Resolve-Consensus $pair
                if($result.Resolved){
                    $resolved[$pair]=[long]$result.Value
                    Add-Summary ("  - opcional confirmado $pair = $($result.Value) · $($result.Detail)")
                }else{
                    Add-Summary ("  - opcional omitido $pair · $($result.Detail)")
                }
            }
            foreach($pair in $MovementFields){
                $result=Resolve-MovementField $pair
                if($result.Resolved){
                    $resolved[$pair]=[long]$result.Value
                    Add-Summary ("  - movimiento confirmado $pair = $($result.Value) · $($result.Detail)")
                }else{
                    Add-Summary ("  - movimiento omitido $pair · $($result.Detail)")
                }
            }
            if(-not $allRequiredResolved){
                Add-Summary '- PENDIENTE: no se publica nada hasta tener consenso para todos los campos obligatorios. Se reintentara en la proxima ejecucion.'
                Write-Host "::warning title=Catalogo pendiente::$version sin consenso suficiente"
                continue
            }
            $entry=[ordered]@{}
            foreach($pair in $Wanted){
                if(-not $resolved.ContainsKey($pair)){continue}
                $parts=$pair.Split('/',2)
                if(-not $entry.Contains($parts[0])){ $entry[$parts[0]]=[ordered]@{} }
                $entry[$parts[0]][$parts[1]]=[long]$resolved[$pair]
            }
            if($ProbeOnly.Count -gt 0 -or $DryRun){
                Add-Summary '- Candidato verificado por consenso. DryRun/Probe no modifica el catálogo.'
                continue
            }
            $newEntries[$version]=$entry
        }
        if($ProbeOnly.Count -gt 0 -or $DryRun){ return }
        $unresolvedSource=@($sourceProfiles.Keys | Where-Object { -not $publishedProfiles.ContainsKey($_) -and -not ($newEntries.Keys -contains $_) })
        if($unresolvedSource.Count -gt 0){
            throw ("catalog-source.json contiene perfiles sin firmar que no se resolvieron en esta ejecucion: "+($unresolvedSource -join ', ')+". No se publico nada.")
        }
        if($newEntries.Count -eq 0){ Add-Summary ''; Add-Summary 'No hubo compilaciones publicables en esta ejecucion. El catálogo no cambia.';return }
        $newProfiles=[ordered]@{}
        foreach($property in $sourceDoc.profiles.PSObject.Properties){ $newProfiles[$property.Name]=$property.Value }
        foreach($version in $newEntries.Keys){ $newProfiles[$version]=$newEntries[$version] }
        $newSource=[ordered]@{schema=1;product='AIMWALL';profiles=$newProfiles}
        $newRevision=$currentRevision+1
        $published=$script:UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'",[Globalization.CultureInfo]::InvariantCulture)
        $newEnvelope=New-SignedEnvelope $rsa $newProfiles $newRevision $published
        $utf8=[Text.UTF8Encoding]::new($false)
        [IO.File]::WriteAllText($sourcePath,(($newSource|ConvertTo-Json -Depth 12)+"`n"),$utf8)
        [IO.File]::WriteAllText($catalogPath,$newEnvelope,$utf8)
        Add-Summary ''
        Add-Summary ("## Publicado: revisión $newRevision ($published)")
        Add-Summary ("- Versiones agregadas: "+(@($newEntries.Keys) -join ', '))
        Add-Summary ("- Firma: RSA-SHA256; sobre de "+[Text.Encoding]::UTF8.GetByteCount($newEnvelope)+" bytes")
        if((Invoke-Git @('-C',$RepoRoot,'add','--','catalog-source.json','catalog.json')) -ne 0){ throw 'git add fallo al preparar la publicacion.' }
        if((Invoke-Git @('-C',$RepoRoot,'diff','--cached','--quiet')) -ne 0){
            if($env:GITHUB_ACTIONS -eq 'true'){
                if((Invoke-Git @('-C',$RepoRoot,'config','user.name','github-actions[bot]')) -ne 0){ throw 'No se pudo configurar la identidad de git.' }
                if((Invoke-Git @('-C',$RepoRoot,'config','user.email','41898282+github-actions[bot]@users.noreply.github.com')) -ne 0){ throw 'No se pudo configurar el correo de git.' }
            }
            if((Invoke-Git @('-C',$RepoRoot,'commit','-m',("Catalogo: revision $newRevision · build "+(@($newEntries.Keys) -join ', ')))) -ne 0){ throw 'git commit fallo al publicar el catalogo.' }
            if((Invoke-Git @('-C',$RepoRoot,'push','origin','HEAD:main')) -ne 0){ throw 'git push fallo al publicar el catalogo.' }
            Add-Summary '- Commit y push realizados. Los clientes recibirán esta revisión automáticamente.'
        }
    }finally{
        if($null -ne $rsa){$rsa.Dispose()}
    }
}

try{
    Invoke-Pipeline
    Write-PipelineSummary
}catch{
    Add-Summary ''
    Add-Summary ('**ERROR:** '+$_.Exception.Message)
    Write-PipelineSummary
    throw
}
