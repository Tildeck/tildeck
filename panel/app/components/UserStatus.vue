<script setup lang="ts">
defineProps<{ user: { disabled: boolean, email_verified: boolean, erase_at: string | null } }>()
const { t } = useI18n()
</script>

<template>
  <span
    v-if="user.disabled || user.erase_at"
    class="inline-flex flex-wrap gap-1.5"
  >
    <span
      v-if="user.disabled"
      class="badge bg-danger/10 text-danger"
    >{{ t('users.disabled') }}</span>
    <span
      v-if="user.erase_at"
      class="badge bg-danger/10 text-danger"
    >{{ t('users.deleting') }}</span>
  </span>
  <span
    v-else-if="!user.email_verified"
    class="badge bg-warning/10 text-warning"
  >{{ t('users.unconfirmed') }}</span>
  <span
    v-else
    class="badge bg-success/10 text-success"
  >{{ t('users.active') }}</span>
</template>
