# Lumo pricing and profit plan

Dec 16, 2026 @Haider Ali

## Final products

| Product | App Store ID | Type | Price | Credits |
| --- | --- | --- | --- | --- |
| Starter | `lumo_starter_5` | Consumable, once per user | $0.99 | 5 |
| Plus | `lumo_plus_weekly` | Weekly subscription | $4.99 first week, then $6.99/week | 5 daily |
| Gold (Best value, pre-selected) | `lumo_gold_weekly` | Weekly subscription | $7.99 first week, then $11.99/week | 10 daily |
| Credit pack | `lumo_pack_40` | Consumable | $9.99 | 40 |

Both subscriptions sit in one subscription group ("Lumo Pro"), with Gold ranked above Plus. Apple converts the USD prices to local currency automatically (for example, Pakistan shows Rupee equivalents).

## Credit rules

- Daily credits refill every day (UTC) while the subscription is active. Unused daily credits do not roll over.
- Daily credits are spent first, then purchased credits.
- Purchased credits (Starter, pack) never expire (Apple rule 3.1.1).
- Starter can be bought once per user (the server enforces it).
- 1 generation = 1 credit. A failed or blocked generation refunds its credit.
- Results are kept on the server for 3 days. A result not downloaded within 3 days is deleted with no refund.

## Assumptions behind the numbers

- **AI cost per generation: $0.05.** Nano Banana 2.1 and Nano Banana 3 cost the same: $0.0336 per 1K output image, plus about $0.002 for the input photo and prompt, plus about $0.006–0.011 for thinking. The rest is a buffer for blocked or failed calls that Google still bills.
- **Output size: 1K.** At 2K the cost rises to about $0.065 per generation.
- **Apple fee: 15%** (Small Business Program). You receive 85% of the price.
- **Infrastructure** (AWS, Supabase per request): under $0.001 per generation, included in the buffer.
- **Usage cases:**
  - Best case: 20% of daily credits used.
  - Typical: 40% used.
  - Worst case: 100% used, every credit every day.
- A week has 7 days, so Plus allows up to 35 credits a week and Gold up to 70. A month is about 4.33 weeks.

## Profit per product

Profit = what you receive after Apple − AI cost. Margin = profit ÷ what you receive. Ratio = profit ÷ AI cost.

### Starter — $0.99, 5 credits (once per user)

You receive **$0.84**.

| Case | Credits used | AI cost | Profit | Margin | Profit ÷ cost |
| --- | --- | --- | --- | --- | --- |
| All used | 5 | $0.25 | $0.59 | 70% | 2.4× |

### Plus — first week $4.99

You receive **$4.24**.

| Case | Credits used | AI cost | Profit | Margin | Profit ÷ cost |
| --- | --- | --- | --- | --- | --- |
| Best (20%) | 7 | $0.35 | $3.89 | 92% | 11× |
| Typical (40%) | 14 | $0.70 | $3.54 | 83% | 5.1× |
| Worst (100%) | 35 | $1.75 | $2.49 | 59% | 1.4× |

### Plus — every week after, $6.99

You receive **$5.94**.

| Case | Credits used | AI cost | Profit | Margin | Profit ÷ cost |
| --- | --- | --- | --- | --- | --- |
| Best (20%) | 7 | $0.35 | $5.59 | 94% | 16× |
| Typical (40%) | 14 | $0.70 | $5.24 | 88% | 7.5× |
| Worst (100%) | 35 | $1.75 | $4.19 | 71% | 2.4× |

### Gold — first week $7.99

You receive **$6.79**.

| Case | Credits used | AI cost | Profit | Margin | Profit ÷ cost |
| --- | --- | --- | --- | --- | --- |
| Best (20%) | 14 | $0.70 | $6.09 | 90% | 8.7× |
| Typical (40%) | 28 | $1.40 | $5.39 | 79% | 3.9× |
| Worst (100%) | 70 | $3.50 | $3.29 | 48% | 0.9× |

### Gold — every week after, $11.99

You receive **$10.19**.

| Case | Credits used | AI cost | Profit | Margin | Profit ÷ cost |
| --- | --- | --- | --- | --- | --- |
| Best (20%) | 14 | $0.70 | $9.49 | 93% | 14× |
| Typical (40%) | 28 | $1.40 | $8.79 | 86% | 6.3× |
| Worst (100%) | 70 | $3.50 | $6.69 | 66% | 1.9× |

### Credit pack — $9.99, 40 credits

You receive **$8.49**. Pack credits never expire, so plan for all of them being used.

| Case | Credits used | AI cost | Profit | Margin | Profit ÷ cost |
| --- | --- | --- | --- | --- | --- |
| All used | 40 | $2.00 | $6.49 | 76% | 3.2× |

## Plus vs Gold: why Gold is worth pushing

| Weekly profit per user (full price) | Plus | Gold | Gold earns more |
| --- | --- | --- | --- |
| Typical | $5.24 | $8.79 | +$3.55 |
| Worst | $4.19 | $6.69 | +$2.50 |

Gold's margin is almost the same as Plus (86% vs 88% typical), but it leaves more dollars per user. Even the heaviest Gold user earns you more than a typical Plus user. The paywall pre-selects Gold with a "Best value" badge.

## Profit per subscriber per month (typical user)

|  | First month (intro week + 3.33 weeks) | Every month after (4.33 weeks) |
| --- | --- | --- |
| Plus | ≈ $21.00 | ≈ $22.70 |
| Gold | ≈ $34.70 | ≈ $38.10 |

## Example: 100 subscribers

70 on Plus and 30 on Gold, typical usage, full price:

- Weekly profit: 70 × $5.24 + 30 × $8.79 = **≈ $630**
- Monthly profit: **≈ $2,730**, before fixed costs

## Fixed costs (separate from the per-user numbers)

| Item | Cost |
| --- | --- |
| Apple Developer Program | $99 a year (≈ $8.25 a month) |
| Supabase | Free plan to start; Pro $25 a month when needed |
| AWS (Lambda, S3, SQS, logs) | A few dollars a month at early volume |
| RevenueCat | Free up to $2,500 monthly tracked revenue, then 1% |
| Gemini API | Prepaid credit; no monthly fee |

## Things that change these numbers

- **Without the Small Business Program**, Apple takes 30%: Plus full price leaves $4.89 instead of $5.94, and Gold $8.39 instead of $10.19. Join the program before launch.
- **Sales tax and VAT.** In countries where Apple's price includes VAT (most of Europe, for example), Apple removes the tax before paying you, so what you receive there is lower than the table shows.
- **2K output** raises the AI cost per generation from about $0.05 to about $0.065.
- **Real usage.** Typical usage is an estimate. Once real Gemini calls run, the backend logs the exact cost of every job. Check average Gold usage after launch, and change the Gold credits, the Gold intro price or the pack size if average usage goes above about 60%.

## Decisions still to make later

- Change the Gold intro price to $8.99 if first-week Gold users turn out to be mostly heavy users.
- Consider a second pack only if users ask for one.
