<script setup lang="ts">
const { t } = useI18n()
</script>

<template>
  <p
    class="rounded-2xl border border-warning/40 bg-warning/10 p-4 text-sm"
    role="status"
  >
    {{ t('teams.off') }}
  </p>
</template>
