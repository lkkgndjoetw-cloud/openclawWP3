<# 
.SYNOPSIS
    Smart LLM caller that tries multiple free API providers in order, falling back to the next if one fails or is out of quota.
.DESCRIPTION
    The script attempts to call a list of configured LLM providers. For each provider, it checks if the required API key is available in environment variables.
    If the key exists, it makes a request to the provider's API. If the request succeeds, it returns the generated text.
    If the request fails (due to error, rate limit, or quota exceeded), it logs the failure and tries the next provider.
    If all providers fail, it throws an error.
.PARAMETER Prompt
    The prompt to send to the LLM.
.PARAMETER MaxTokens
    Maximum number of tokens to generate (default: 500).
.PARAMETER Temperature
    Sampling temperature (default: 0.7).
.EXAMPLE
    .\smart-llm.ps1 -Prompt "Explain quantum computing in simple terms." -MaxTokens 250 -Temperature 0.5
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$Prompt,
    
    [int]$MaxTokens = 500,
    
    [double]$Temperature = 0.7
)

# Define the list of providers in order of preference.
# Each provider is a hashtable with:
#   Name: A friendly name for logging.
#   CheckEnv: The environment variable name that must be set for this provider to be used.
#   Invoke: A scriptblock that takes ($prompt, $maxTokens, $temperature) and returns the generated text or throws on failure.
$providers = @(
    @{
        Name = "Groq"
        CheckEnv = "GROQ_API_KEY"
        Invoke = {
            param($prompt, $maxTokens, $temperature)
            $apiKey = $env:GROQ_API_KEY
            if (-not $apiKey) { throw "GROQ_API_KEY not set" }
            
            $body = @{
                model            = "llama3-70b-8192"   # free tier model
                messages         = @(@{ role = "user"; content = $prompt })
                temperature      = $temperature
                max_tokens       = $maxTokens
            } | ConvertTo-Json -Depth 5
            
            $response = Invoke-RestMethod -Method Post -Uri "https://api.groq.com/openai/v1/chat/completions" `
                -Headers @{ Authorization = "Bearer $apiKey"; "Content-Type" = "application/json" } `
                -Body $body -ErrorAction Stop
            
            return $response.choices[0].message.content
        }
    },
    @{
        Name = "Together AI"
        CheckEnv = "TOGETHER_AI_API_KEY"
        Invoke = {
            param($prompt, $maxTokens, $temperature)
            $apiKey = $env:TOGETHER_AI_API_KEY
            if (-not $apiKey) { throw "TOGETHER_AI_API_KEY not set" }
            
            $body = @{
                model      = "meta-llama/Llama-3-70b-chat-hf"   # free tier model
                messages   = @(@{ role = "user"; content = $prompt })
                temperature= $temperature
                max_tokens = $maxTokens
            } | ConvertTo-Json -Depth 5
            
            $response = Invoke-RestMethod -Method Post -Uri "https://api.together.xyz/v1/chat/completions" `
                -Headers @{ Authorization = "Bearer $apiKey"; "Content-Type" = "application/json" } `
                -Body $body -ErrorAction Stop
            
            return $response.choices[0].message.content
        }
    },
    @{
        Name = "Hugging Face"
        CheckEnv = "HF_TOKEN"
        Invoke = {
            param($prompt, $maxTokens, $temperature)
            $token = $env:HF_TOKEN
            if (-not $token) { throw "HF_TOKEN not set" }
            
            # Using a popular free model; you can change this.
            $model = "Qwen/Qwen2.5-72B-Instruct"
            
            $body = @{
                inputs = $prompt
                parameters = @{
                    temperature      = $temperature
                    max_new_tokens   = $maxTokens
                    return_full_text = $false
                }
            } | ConvertTo-Json -Depth 5
            
            $response = Invoke-RestMethod -Method Post -Uri "https://api-inference.huggingface.co/models/$model" `
                -Headers @{ Authorization = "Bearer $token"; "Content-Type" = "application/json" } `
                -Body $body -ErrorAction Stop
            
            # HF returns an array of objects with generated_text
            if ($response -is [array] -and $response.Count -gt 0) {
                return $response[0].generated_text
            } elseif ($response -is [hashtable] -and $response.ContainsKey("generated_text")) {
                return $response.generated_text
            } else {
                throw "Unexpected response format from Hugging Face API"
            }
        }
    },
    @{
        Name = "Replicate"
        CheckEnv = "REPLICATE_API_TOKEN"
        Invoke = {
            param($prompt, $maxTokens, $temperature)
            $token = $env:REPLICATE_API_TOKEN
            if (-not $token) { throw "REPLICATE_API_TOKEN not set" }
            
            # Using Llama 3 70B instruct version on Replicate
            $version = "meta/meta-llama-3-70b-instruct"
            
            $body = @{
                version = $version
                input   = @{
                    prompt      = $prompt
                    temperature = $temperature
                    max_new_tokens = $maxTokens
                }
            } | ConvertTo-Json -Depth 5
            
            # Start prediction
            $response = Invoke-RestMethod -Method Post -Uri "https://api.replicate.com/v1/predictions" `
                -Headers @{ Authorization = "Token $token"; "Content-Type" = "application/json" } `
                -Body $body -ErrorAction Stop
            
            # Poll for completion
            $getUrl = $response.urls.get
            while ($true) {
                $statusResp = Invoke-RestMethod -Method Get -Uri $getUrl `
                    -Headers @{ Authorization = "Token $token" } -ErrorAction Stop
                if ($statusResp.status -in @("succeeded", "failed", "canceled")) {
                    break
                }
                Start-Sleep -Seconds 2
            }
            
            if ($statusResp.status -ne "succeeded") {
                throw "Replicate prediction failed with status: $($statusResp.status)"
            }
            
            # Output is an array of strings; join them.
            $output = $statusResp.output
            if ($output -is [array]) {
                return $output -join ""
            } else {
                return $output
            }
        }
    },
    @{
        Name = "Google Gemini"
        CheckEnv = "GEMINI_API_KEY"
        Invoke = {
            param($prompt, $maxTokens, $temperature)
            $apiKey = $env:GEMINI_API_KEY
            if (-not $apiKey) { throw "GEMINI_API_KEY not set" }
            
            # Using Gemini 1.5 Flash (free tier)
            $uri = "https://generativelanguage.googleapis.com/v1beta/models/gemini-1.5-flash:generateContent?key=$apiKey"
            
            $body = @{
                contents = @(@{
                    parts = @(@{ text = $prompt })
                })
                generationConfig = @{
                    temperature      = $temperature
                    maxOutputTokens  = $maxTokens
                }
            } | ConvertTo-Json -Depth 5
            
            $response = Invoke-RestMethod -Method Post -Uri $uri `
                -Headers @{ "Content-Type" = "application/json" } `
                -Body $body -ErrorAction Stop
            
            # Extract text from candidates
            if ($response.candidates -and $response.candidates.Length -gt 0) {
                $textParts = $response.candidates[0].content.parts |
                    Where-Object { $_.text } |
                    Select-Object -ExpandProperty text
                return $textParts -join ""
            } else {
                throw "No candidate returned from Gemini API"
            }
        }
    },
    @{
        Name = "Ollama (Local)"
        CheckEnv = $null   # No API key needed, but we check if ollama command exists
        Invoke = {
            param($prompt, $maxTokens, $temperature)
            # Check if ollama is available
            $ollamaPath = Get-Command ollama -ErrorAction SilentlyContinue
            if (-not $ollamaPath) {
                throw "Ollama not found in PATH. Please install Ollama and ensure a model is pulled."
            }
            
            # We'll use the default model; you can specify a model name via environment variable OLLAMA_MODEL
            $model = $env:OLLAMA_MODEL
            if (-not $model) { $model = "llama3" } # default to llama3 if not set
            
            $body = @{
                model  = $model
                prompt = $prompt
                stream = $false
                options = @{
                    temperature      = $temperature
                    num_predict      = $maxTokens
                }
            } | ConvertTo-Json -Depth 5
            
            $response = Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:11434/api/generate" `
                -Headers @{ "Content-Type" = "application/json" } `
                -Body $body -ErrorAction Stop
            
            return $response.response
        }
    }
)

# Helper function to log messages
function Write-Log {
    param(
        [string]$Message,
        [string]$Level = "INFO"
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$timestamp] [$Level] $Message"
}

# Try each provider in order
$lastError = $null
foreach ($provider in $providers) {
    $name = $provider.Name
    $checkEnv = $provider.CheckEnv
    
    # If CheckEnv is set, verify the environment variable exists
    if ($checkEnv) {
        $value = Get-Item -Path "Env:$checkEnv" -ErrorAction SilentlyContinue
        if (-not $value) {
            Write-Log "Skipping $name: environment variable '$checkEnv' not set." "WARN"
            continue
        }
    }
    
    Write-Log "Attempting to use $name..."
    try {
        $result = & $provider.Invoke $Prompt $MaxTokens $Temperature
        Write-Log "Successfully generated response using $name." "INFO"
        return $result
    } catch {
        $lastError = $_
        Write-Log "Failed to use $name: $($_.Exception.Message)" "ERROR"
        # Continue to next provider
    }
}

# If we got here, all providers failed
$errorMsg = "All LLM providers failed. Last error: $($lastError.Exception.Message)"
Write-Log $errorMsg "ERROR"
throw $errorMsg