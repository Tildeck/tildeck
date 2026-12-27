<script setup lang="ts">
defineProps<{ member: { owner: boolean, left_at: string | null, cut_off_at: string | null } }>()
const { t } = useI18n()
</script>

<template>
  <span
    v-if="member.owner"
    class="badge bg-brand/10 text-brand"
  >{{ t('team.owner') }}</span>
  <span
    v-if="member.left_at"
    class="badge bg-warning/10 text-warning"
  >{{ t('team.left') }}</span>
  <span
    v-if="member.cut_off_at"
    class="badge bg-danger/10 text-danger"
  >{{ t('team.cutOffMark') }}</span>
</template>
