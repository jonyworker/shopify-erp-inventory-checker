<script setup>
import { computed, ref, watch } from 'vue'
import { supabase } from '@/lib/supabaseClient'
import { currentUser } from '@/stores/authState'
import { usePermission } from '@/composables/usePermission'
import { rrpReleaseSignal } from '@/stores/rrpNoticeState'

const { can, permissionUserId, permissionReady } = usePermission()
const owner = computed(() => permissionReady.value && permissionUserId.value === currentUser.value?.id &&
  can('rrpMaintenance.view') ? currentUser.value?.id : null)
const notices = ref([])
const errorMessage = ref('')
let requestVersion = 0

watch([owner, rrpReleaseSignal], async ([user]) => {
  const version = ++requestVersion
  notices.value = []
  errorMessage.value = ''
  if (!user) return
  const { data, error } = await supabase.rpc('pts_rrp_notices')
  if (version === requestVersion && !error) notices.value = data
}, { immediate: true })

async function markRead() {
  const user = owner.value
  const { error } = await supabase.rpc('pts_rrp_mark_read', { p_version: notices.value[0].id })
  if (owner.value !== user) return
  if (error) errorMessage.value = '無法標記為已讀，請稍後重試。'
  else rrpReleaseSignal.value++
}

const formatDate = new Intl.DateTimeFormat('zh-TW', { dateStyle: 'short', timeZone: 'Asia/Taipei' })
</script>

<template>
  <details v-if="notices.length" class="mt-3 rounded-md border border-amber-200 bg-amber-50 p-2 text-xs">
    <summary class="cursor-pointer font-medium">RRP 調價有未讀更新</summary>
    <ul class="mt-2 max-h-36 space-y-1 overflow-auto">
      <li v-for="notice in notices" :key="notice.id">
        版本 {{ notice.id }} · {{ notice.retail_changes }} 筆 · {{ formatDate.format(new Date(notice.published_at)) }}
      </li>
    </ul>
    <button class="mt-2 underline" @click="markRead">標記全部為已讀</button>
    <p v-if="errorMessage" role="alert">{{ errorMessage }}</p>
  </details>
</template>
