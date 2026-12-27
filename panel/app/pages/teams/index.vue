<script setup lang="ts">
const { t } = useI18n()
const { call } = useAdmin()
const { date, count } = useFormat()
useHead({ title: () => t('nav.teams') })

interface TeamRow {
  id: string
  name: string
  created_at: string
  members: number
  vaults: number
  managed: boolean
}
interface TeamList { teams_on: boolean, teams: TeamRow[] }

const { data: list, error, status, refresh } = useAsyncData('admin-teams', () => call<TeamList>('/teams'), { server: false })
const query = ref('')
const shown = computed(() => {
  const q = query.value.trim().toLowerCase()
  return (list.value?.teams ?? []).filter(team => !q || team.name.toLowerCase().includes(q))
})
</script>

<template>
  <div class="mx-auto flex max-w-6xl flex-col gap-6 px-4 py-8 lg:px-6 lg:py-10">
    <header class="flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
      <div>
        <h1 class="text-3xl font-extrabold tracking-tight">
          {{ t('teams.title') }}
        </h1>
        <p class="mt-2 max-w-2xl text-muted">
          {{ t('teams.intro') }}
        </p>
      </div>
      <input
        v-model="query"
        type="search"
        class="field sm:max-w-xs"
        :placeholder="t('teams.search')"
        :aria-label="t('teams.search')"
      >
    </header>

    <TeamsOff v-if="list && !list.teams_on" />

    <AppLoading v-if="status === 'pending' && !list" />
    <AppError
      v-else-if="error"
      @retry="refresh"
    />
    <p
      v-else-if="!shown.length"
      class="card p-8 text-center text-muted"
    >
      {{ list?.teams.length ? t('teams.noMatch') : t('teams.empty') }}
    </p>

    <template v-else>
      <ul class="card divide-y divide-line sm:hidden">
        <li
          v-for="team in shown"
          :key="team.id"
        >
          <NuxtLink
            :to="`/teams/${team.id}`"
            class="flex flex-col gap-1.5 px-4 py-3 hover:bg-tint/60"
          >
            <div class="flex items-start justify-between gap-3">
              <bdi class="min-w-0 break-words font-semibold">{{ team.name }}</bdi>
              <TeamStatus :team="team" />
            </div>
            <span class="text-xs text-muted">
              {{ t('teams.memberCount', team.members) }}, {{ t('teams.vaultCount', team.vaults) }}
            </span>
            <span class="text-xs text-muted">{{ t('users.created', { date: date(team.created_at) }) }}</span>
          </NuxtLink>
        </li>
      </ul>

      <div class="card hidden overflow-x-auto sm:block">
        <table class="w-full text-sm">
          <thead class="border-b border-line text-start text-xs uppercase tracking-wide text-muted">
            <tr>
              <th class="px-4 py-3 text-start font-medium">
                {{ t('teams.name') }}
              </th>
              <th class="px-4 py-3 text-start font-medium">
                {{ t('users.status') }}
              </th>
              <th class="px-4 py-3 text-end font-medium">
                {{ t('teams.members') }}
              </th>
              <th class="px-4 py-3 text-end font-medium">
                {{ t('teams.vaults') }}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr
              v-for="team in shown"
              :key="team.id"
              class="border-b border-line last:border-0 hover:bg-tint/60"
            >
              <td class="px-4 py-3 [overflow-wrap:anywhere]">
                <NuxtLink
                  :to="`/teams/${team.id}`"
                  class="font-semibold text-ink hover:text-brand"
                >
                  <bdi>{{ team.name }}</bdi>
                </NuxtLink>
                <div class="text-xs text-muted">
                  {{ t('users.created', { date: date(team.created_at) }) }}
                </div>
              </td>
              <td class="px-4 py-3">
                <TeamStatus :team="team" />
              </td>
              <td class="num px-4 py-3 text-end">
                {{ count(team.members) }}
              </td>
              <td class="num px-4 py-3 text-end">
                {{ count(team.vaults) }}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </template>
  </div>
</template>
