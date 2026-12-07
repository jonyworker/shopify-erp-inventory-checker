import { calculateDiscountPrice, DISCOUNT_PERCENTS, ERP_PRICE_COLUMNS } from './erpPriceUpdateExport.js'

const discountColumns = ERP_PRICE_COLUMNS.filter((_, index) => index >= 4 && index % 2 === 0)
const requiredColumns = ['品項編碼', '零售價', ...discountColumns]

function text(value) {
  return String(value ?? '').trim()
}

function price(value) {
  const normalized = text(value).replace(/,/g, '')
  return normalized === '' ? null : Number(normalized)
}

function isMissing(value) {
  return text(value) === '' || price(value) === 0
}

export function auditErpDiscounts(rows, { checkPrices = false } = {}) {
  const headers = Object.keys(rows[0] ?? {})
  const absent = requiredColumns.filter(column => !headers.includes(column))
  if (absent.length) throw new Error('缺少必要欄位：' + absent.join('、'))

  const codeCounts = new Map()
  for (const row of rows) {
    const code = text(row.品項編碼).toUpperCase()
    if (code) codeCounts.set(code, (codeCounts.get(code) ?? 0) + 1)
  }

  const findings = []
  for (const row of rows) {
    const code = text(row.品項編碼)
    const retail = price(row.零售價)
    if (!code || !Number.isFinite(retail) || retail <= 0) continue

    const missing = discountColumns.filter(column => isMissing(row[column]))
    const expected = discountColumns.map((_, index) =>
      calculateDiscountPrice(retail, DISCOUNT_PERCENTS[index])
    )
    const differences = discountColumns.flatMap((column, index) => {
      const actual = price(row[column])
      if (isMissing(row[column]) || actual === expected[index]) return []
      return [`${column}：${text(row[column])} → ${expected[index]}`]
    })
    if (checkPrices ? !differences.length : !missing.length) continue

    const duplicate = codeCounts.get(code.toUpperCase()) > 1
    const invalid = discountColumns.some(column => !isMissing(row[column]) &&
      (!Number.isFinite(price(row[column])) || price(row[column]) < 0))
    const status = [duplicate && '品項編碼重複', invalid && '折扣價格式異常'].filter(Boolean).join('、')
    const update = {
      廠商產品編碼: text(row.廠商產品編碼),
      品項編碼: code,
      '出庫單價/零售價': retail,
      '出庫單價/零售價是否含稅': 1
    }

    discountColumns.forEach((column, index) => {
      const isMissingDiscount = missing.includes(column)
      const shouldCalculate = checkPrices ? !isMissingDiscount : isMissingDiscount
      update[column] = shouldCalculate ? expected[index] : price(row[column]) ?? ''
      update[ERP_PRICE_COLUMNS[index * 2 + 5]] = 'Y'
    })

    findings.push({
      report: checkPrices
        ? {
            品項編碼: code,
            品項名稱: text(row['英文名稱']) || text(row['廠商產品英文名稱']) || text(row['廠商產品發票英文名稱']),
            零售價: retail,
            折扣價差異: differences.join('；'),
            來源工作表: row.來源工作表,
            來源列號: row.來源列號,
            資料問題: status
          }
        : { ...row, 缺少欄位數: missing.length, 缺少折扣標記: missing.join('、'), 資料問題: status },
      update: status ? null : update
    })
  }

  return findings
}
