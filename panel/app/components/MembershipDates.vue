<script setup lang="ts">
const props = defineProps<{ member: { joined_at: string | null, left_at: string | null, cut_off_at: string | null } }>()
const { t } = useI18n()
const { date } = useFormat()

const dates = computed(() => [
  props.member.joined_at && t('team.joinedOn', { date: date(props.member.joined_at) }),
  props.member.left_at && t('team.leftOn', { date: date(props.member.left_at) }),
  props.member.cut_off_at && t('team.cutOffOn', { date: date(props.member.cut_off_at) }),
].filter(Boolean).join(', '))
</script>

<template>
  <div class="text-xs text-muted">
    {{ dates }}
  </div>
</template>
