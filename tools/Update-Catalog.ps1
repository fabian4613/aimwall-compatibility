param(
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot),
    [string]$PrivateKeyXml = $env:CATALOG_PRIVATE_KEY,
    [switch]$DryRun,
    [string[]]$ProbeOnly = @()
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
    try{
        $response=Invoke-WebRequest -Uri $Url -TimeoutSec $TimeoutSec -UseBasicParsing -Headers @{'User-Agent'='AIMWALL-CatalogBot/1.0';Accept='application/json,*/*'} -ErrorAction Stop
        if([int]$response.StatusCode -ne 200){ return $null }
        if($response.RawContentLength -gt 4MB){ return $null }
        return [string]$response.Content
    }catch{
        return $null
    }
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
$OptionalWanted=@('Player/Team')
$Wanted=@($SupportedRequired)+@($OptionalWanted)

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
    foreach($pair in $Wanted){
        $parts=$pair.Split('/',2);$group=Get-Prop $Offsets $parts[0]
        if($null -eq $group){continue}
        $value=Get-Prop $group $parts[1]
        if($null -eq $value -or -not($value -is [int] -or $value -is [long])){continue}
        $number=[long]$value
        if($number -le 0 -or $number -gt [uint32]::MaxValue){continue}
        $fields[$pair]=$number
    }
    return $fields
}

$script:Candidates=@{}
$script:SourceStatus=[ordered]@{}

function Get-VexorCandidates([string]$Version){
    $url="https://getvexor.fyi/$Version/offsets.json"
    $text=Get-HttpText $url
    if($null -eq $text){ $script:SourceStatus['getvexor']='sin respuesta';return }
    try{ $doc=$text|ConvertFrom-Json -ErrorAction Stop }catch{ $script:SourceStatus['getvexor']='JSON invalido';return }
    if((Get-Prop $doc 'Roblox Version') -ne $Version){ $script:SourceStatus['getvexor']='identidad distinta';return }
    $fields=Select-WantedFields (Get-Prop $doc 'Offsets')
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
        $fields=Select-WantedFields (Get-Prop $doc 'Offsets')
        if($fields.Count -eq 0){continue}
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
        if($null -eq $value -or -not($value -is [int] -or $value -is [long])){continue}
        $number=[long]$value
        if($number -gt 0 -and $number -le [uint32]::MaxValue){ $fields[$pair]=$number }
    }
    $script:Candidates['dems']=$fields
    $script:SourceStatus['dems']="OK ($($fields.Count) campos utiles)"
}

function Resolve-Consensus([string]$Pair){
    $entries=@()
    foreach($name in @('getvexor','heliyyn','dems')){
        if($script:Candidates.ContainsKey($name) -and $script:Candidates[$name].ContainsKey($Pair)){
            $entries+=[pscustomobject]@{Source=$name;Value=[long]$script:Candidates[$name][$Pair]}
        }
    }
    if($entries.Count -eq 0){
        return [pscustomobject]@{Resolved=$false;Value=0;Detail='sin valores publicados'}
    }
    $groups=@($entries|Group-Object Value|Sort-Object -Property @{Expression={$_.Count};Descending=$true},@{Expression={[long]$_.Name};Descending=$false})
    $top=$groups[0]
    $topSources=@($top.Group|ForEach-Object{$_.Source})
    $detail=($entries|ForEach-Object{"$($_.Source)=$($_.Value)"}) -join ', '
    $unique=($top.Count -ge 2 -and ($groups.Count -eq 1 -or $top.Count -gt $groups[1].Count))
    if($unique){
        return [pscustomobject]@{Resolved=$true;Value=[long]$top.Name;Detail="acuerdo $($top.Count) fuentes ($($topSources -join ', ')): $detail"}
    }
    return [pscustomobject]@{Resolved=$false;Value=0;Detail="sin consenso suficiente: $detail"}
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
    $existing=@{}
    foreach($property in $sourceDoc.profiles.PSObject.Properties){ $existing[$property.Name.ToLowerInvariant()]=$true }
    $envelopeDoc=Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8|ConvertFrom-Json
    $oldPayloadBytes=[Convert]::FromBase64String([string]$envelopeDoc.payload)
    $oldSignature=[Convert]::FromBase64String([string]$envelopeDoc.signature)
    $oldPayload=[Text.Encoding]::UTF8.GetString($oldPayloadBytes)|ConvertFrom-Json
    $currentRevision=[int]$oldPayload.revision
    $rsa=$null
    if(-not $DryRun -or $ProbeOnly.Count -eq 0){
        $rsa=New-RsaFromPrivateXml $PrivateKeyXml
        if($oldSignature.Length -ne $rsa.KeySize/8 -or -not $rsa.VerifyData($oldPayloadBytes,[Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'),$oldSignature)){
            throw 'La clave del pipeline no corresponde a la firma del catalogo publicado. No se modifico nada.'
        }
    }
    try{
        Add-Summary '# AIMWALL · pipeline del catálogo de compatibilidad'
        Add-Summary ''
        Add-Summary ("- Ejecución UTC: "+$script:UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"))
        Add-Summary ("- Catálogo actual: revisión $currentRevision con $($existing.Count) versiones")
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
            Get-VexorCandidates $version
            Get-HeliyynCandidates $version
            Get-DemsCandidates $version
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
