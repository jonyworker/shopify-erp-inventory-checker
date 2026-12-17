function normalize(value) {
  return String(value ?? '').trim().toLowerCase()
}

export function getProductDuplicateMessages(products, form, editingId = null) {
  const name = normalize(form.name)
  const sku = normalize(form.sku)
  const candidates = products.filter(product => product.id !== editingId)

  const nameMatch = name && candidates.find(product => normalize(product.name) === name)
  const skuMatch = sku && candidates.find(product => normalize(product.sku) === sku)

  return {
    name: nameMatch
      ? `品名已存在：${nameMatch.name}${nameMatch.is_active === false ? '（已停用）' : ''}`
      : '',
    sku: skuMatch
      ? `SKU 已存在：${skuMatch.sku}（${skuMatch.name}）${skuMatch.is_active === false ? '（已停用）' : ''}`
      : ''
  }
}

export function getProductUniqueErrorMessage(error) {
  if (error?.code !== '23505') return ''

  const message = String(error.message ?? '')
  if (message.includes('products_unique_normalized_name')) {
    return '品名已存在，請確認是否為既有產品。'
  }
  if (message.includes('products_unique_normalized_sku') || message.includes('products_sku_key')) {
    return 'SKU 已存在，請確認是否為既有產品。'
  }

  return '品名或 SKU 已存在，請確認是否為既有產品。'
}
