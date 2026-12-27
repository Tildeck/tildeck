<script setup lang="ts">
defineProps<{ team: { managed: boolean } }>()
const { t } = useI18n()
</script>

<template>
  <span
    class="badge"
    :class="team.managed ? 'bg-success/10 text-success' : 'bg-warning/10 text-warning'"
  >{{ team.managed ? t('teams.managed') : t('teams.unmanaged') }}</span>
</template>
