-- CC Switch v4.0.21: cache-normalized input; recent details + archived daily rows.
-- Only usage fields leave the source database. No providers, keys or conversation text.
WITH proxies AS MATERIALIZED (
 SELECT app_type, input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens,
        input_token_semantics, created_at, model
 FROM proxy_request_logs WHERE COALESCE(data_source,'proxy')='proxy' AND status_code>=200 AND status_code<300
), effective AS (
 SELECT l.* FROM proxy_request_logs l
 WHERE NOT (
  COALESCE(l.data_source,'proxy') IN ('session_log','codex_session','gemini_session','opencode_session')
  AND EXISTS (
   SELECT 1 FROM proxies p
   WHERE p.app_type IN (l.app_type,CASE WHEN l.app_type='claude' THEN 'claude-desktop' ELSE l.app_type END)
    AND p.input_tokens=l.input_tokens AND p.output_tokens=l.output_tokens
    AND p.cache_read_tokens=l.cache_read_tokens
    AND (p.cache_creation_tokens=l.cache_creation_tokens
     OR (l.cache_creation_tokens=0 AND l.data_source IN ('codex_session','gemini_session','opencode_session'))
     OR (p.cache_creation_tokens=0 AND p.input_token_semantics=0 AND l.data_source='codex_session'))
    AND p.created_at BETWEEN l.created_at-600 AND l.created_at+600
    AND (LOWER(p.model)=LOWER(l.model) OR LOWER(p.model)='unknown' OR LOWER(l.model)='unknown')
  )
 )
), timed AS (
 SELECT *,
  CASE WHEN COALESCE(data_source,'proxy')='proxy' AND first_token_ms>=0
   AND output_tokens>=100 AND latency_ms-first_token_ms>=100 THEN 1 ELSE 0 END AS measured,
  -- The overall clock includes the wait even when the same call has a streaming clock.
  CASE WHEN output_tokens>=200 AND latency_ms>=1000 THEN 1 ELSE 0 END AS estimated
 FROM effective
), combined AS (
 SELECT date(created_at,'unixepoch','+8 hours') AS day,app_type,model,
  1 AS requests,input_tokens,output_tokens,cache_read_tokens,cache_creation_tokens,input_token_semantics,total_cost_usd,
  CASE WHEN measured=1 THEN output_tokens ELSE 0 END AS speed_output,
  CASE WHEN measured=1 THEN latency_ms-first_token_ms ELSE 0 END AS speed_ms,
  measured AS speed_samples,
  CASE WHEN estimated=1 THEN output_tokens ELSE 0 END AS est_output,
  CASE WHEN estimated=1 THEN latency_ms ELSE 0 END AS est_ms,
  estimated AS est_samples
 FROM timed
 UNION ALL
 SELECT date,app_type,model,request_count,input_tokens,output_tokens,cache_read_tokens,cache_creation_tokens,input_token_semantics,total_cost_usd,
  0,0,0,0,0,0
 FROM usage_daily_rollups
), normalized AS (
 SELECT day,CASE WHEN app_type='claude-desktop' THEN 'claude' ELSE app_type END AS tool,model,requests,
  CASE WHEN input_token_semantics=2 THEN input_tokens
   WHEN app_type IN ('codex','gemini','grokbuild') AND input_token_semantics=1
    AND input_tokens>=cache_read_tokens+cache_creation_tokens THEN input_tokens-cache_read_tokens-cache_creation_tokens
   WHEN app_type IN ('codex','gemini','grokbuild') AND input_token_semantics=0
    AND input_tokens>=cache_read_tokens THEN input_tokens-cache_read_tokens
   ELSE input_tokens END AS fresh_input,
  output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,
  speed_output,speed_ms,speed_samples,est_output,est_ms,est_samples
 FROM combined
)
SELECT day,tool,model,SUM(requests) AS requests,SUM(fresh_input) AS inputTokens,
 SUM(output_tokens) AS outputTokens,SUM(cache_read_tokens) AS cacheReadTokens,
 SUM(cache_creation_tokens) AS cacheWriteTokens,
 SUM(fresh_input+output_tokens+cache_read_tokens+cache_creation_tokens) AS totalTokens,
 0 AS missingTokenRows,SUM(CAST(NULLIF(TRIM(total_cost_usd),'') AS REAL)) AS costUSD,
 SUM(CASE WHEN NULLIF(TRIM(total_cost_usd),'') IS NULL THEN requests ELSE 0 END) AS missingCostRows,
 SUM(speed_output) AS speedOutputTokens,SUM(speed_ms) AS speedGenerationMs,SUM(speed_samples) AS speedSamples,
 SUM(est_output) AS estimatedSpeedOutputTokens,SUM(est_ms) AS estimatedSpeedDurationMs,SUM(est_samples) AS estimatedSpeedSamples
FROM normalized GROUP BY day,tool,model ORDER BY day,tool,model;
