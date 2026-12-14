#!/usr/bin/env bash
# Actual spend this month (by service) vs the variant budget ($40).
. "$(dirname "$0")/lib.sh"
first=$(date -u +%Y-%m-01); tomorrow=$(date -u -d tomorrow +%F)
aws ce get-cost-and-usage --region us-east-1 --time-period "Start=$first,End=$tomorrow" --granularity MONTHLY \
  --metrics UnblendedCost --group-by Type=DIMENSION,Key=SERVICE \
  --query 'ResultsByTime[0].Groups[].[Keys[0],Metrics.UnblendedCost.Amount]' --output text \
  | awk -F'\t' '$2 > 0.001 {printf "%-45s $%.2f\n", $1, $2; t += $2} END {printf "%-45s $%.2f\n", "TOTAL this month", t}'
aws budgets describe-budget --account-id "$(aws sts get-caller-identity --query Account --output text)" \
  --budget-name "$PREFIX-monthly-40usd" --query 'Budget.[BudgetLimit.Amount,CalculatedSpend.ActualSpend.Amount,CalculatedSpend.ForecastedSpend.Amount]' --output text \
  | awk '{printf "budget $%s | actual $%s | forecast $%s\n", $1, $2, $3}'
