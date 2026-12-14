<script setup>
import { ref } from 'vue'
import { supabase } from '@/lib/supabaseClient'
import { usePermission } from '@/composables/usePermission'
import { rrpWorkbookFile } from '@/utils/rrpMaintenance'

const emit = defineEmits(['select'])
const { can } = usePermission()
const loading = ref(false)
const errorMessage = ref('')

async function selectPublished() {
  loading.value = true
  errorMessage.value = ''
  try {
    const { data, error } = await supabase.rpc('pts_rrp_list')
    if (error) throw error
    const rows = data.rows.filter(row => row.status === 'active')
    if (!rows.length) throw new Error('目前沒有已發佈的 RRP 商品。')
    emit('select', rrpWorkbookFile({ ...data, rows }))
  } catch (error) {
    errorMessage.value = error.message || '無法載入已發佈 RRP。'
  } finally {
    loading.value = false
  }
}
</script>

<template>
  <div v-if="can('rrpMaintenance.view')">
    <button class="rounded border border-slate-300 px-3 py-2 text-sm disabled:opacity-50"
      :disabled="loading" @click="selectPublished">
      {{ loading ? '載入中…' : '使用已發佈 RRP' }}
    </button>
    <p v-if="errorMessage" role="alert" class="mt-1 text-sm text-red-700">{{ errorMessage }}</p>
  </div>
</template>
