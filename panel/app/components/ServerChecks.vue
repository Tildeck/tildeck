<script setup lang="ts">
const { t } = useI18n()
const { call } = useAdmin()

interface ServerHealth {
  email_missing: string[]
  email_password_withheld: boolean
  public_url: string | null
  public_url_https: boolean
  version: string
  release: { state: 'off' | 'current' | 'newer' | 'unknown', latest: string | null }
}
type State = 'good' | 'attention' | 'neutral'
interface Check { id: string, state: State, title: string, text: string, settings: boolean }

const { data: health, error, refresh } = useAsyncData('admin-health', () => call<ServerHealth>('/health'), { server: false })

const checks = computed<Check[]>(() => {
  const h = health.value
  if (!h) return []
  const missing = h.email_missing.map(key => t(`settings.keys.${key}.label`)).join(', ')
  const address = !h.public_url ? 'missing' : h.public_url_https ? 'good' : 'plain'
  return [
    {
      id: 'address',
      state: address === 'good' ? 'good' : 'attention',
      title: t('checks.address.label'),
      text: t(`checks.address.${address}`),
      settings: address !== 'good',
    },
    {
      id: 'email',
      state: missing ? 'attention' : 'good',
      title: t('checks.email.label'),
      text: h.email_password_withheld
        ? t('checks.email.withheld')
        : missing ? t('checks.email.missing', { settings: missing }) : t('checks.email.good'),
      settings: missing !== '',
    },
    {
      id: 'release',
      state: h.release.state === 'current' ? 'good' : h.release.state === 'newer' ? 'attention' : 'neutral',
      title: t('checks.release.label'),
      text: t(`checks.release.${h.release.state}`, { latest: h.release.latest ?? '', version: h.version }),
      settings: h.release.state === 'off',
    },
  ]
})

const dot: Record<State, string> = { good: 'bg-success', attention: 'bg-warning', neutral: 'bg-line' }
const releaseNotes = computed(() => health.value?.release.state === 'newer'
  ? `https://github.com/Tildeck/tildeck/releases/tag/v${health.value.release.latest}`
  : null)
</script>

<template>
  <section class="flex flex-col gap-3">
    <h2 class="text-xl font-bold">
      {{ t('checks.title') }}
    </h2>
    <AppError
      v-if="error"
      @retry="refresh"
    />
    <ul
      v-else-if="health"
      class="card divide-y divide-line"
    >
      <li
        v-for="check in checks"
        :key="check.id"
        class="flex items-start gap-3 p-4"
      >
        <i
          class="mt-1.5 size-2.5 shrink-0 rounded-full"
          :class="dot[check.state]"
          aria-hidden="true"
        />
        <div class="flex min-w-0 flex-1 flex-col gap-1 sm:flex-row sm:gap-6">
          <span class="shrink-0 font-semibold sm:w-44">{{ check.title }}</span>
          <span class="min-w-0 flex-1 text-sm leading-6 text-muted">{{ check.text }}</span>
          <NuxtLink
            v-if="check.settings"
            to="/settings"
            class="shrink-0 text-sm font-semibold leading-6 text-brand hover:underline"
          >{{ t('checks.settings') }}</NuxtLink>
          <a
            v-else-if="check.id === 'release' && releaseNotes"
            :href="releaseNotes"
            target="_blank"
            rel="noopener noreferrer"
            class="shrink-0 text-sm font-semibold leading-6 text-brand hover:underline"
          >{{ t('checks.release.notes') }}</a>
        </div>
      </li>
    </ul>
  </section>
</template>
