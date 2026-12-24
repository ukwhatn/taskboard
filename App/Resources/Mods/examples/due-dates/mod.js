const DAY = 86400000
const startOfDay = time => new Date(time).setHours(0, 0, 0, 0)
const daysLeft = task => (task?.due && task.columnKind === 'open' ? Math.round((startOfDay(`${task.due}T00:00`) - startOfDay($.clock.now())) / DAY) : null)
const tone = days => (days === null ? null : days < 0 ? 'red' : days <= Number($.options.soon) ? 'orange' : null)
const label = days => (days < 0 ? `${-days}日超過` : days === 0 ? '今日' : days === 1 ? '明日' : `あと${days}日`)

// 札: 元の表示をそのまま使い、枠だけを足す
on('ui.render', { component: 'TaskCard' }, ($, e, next) => {
  const color = tone(daysLeft(e.task))
  return color ? Box({ border: `${color}/0.7`, borderWidth: 2, radius: 10 }, next(e)) : next(e)
})

// サイドバー: 題の後ろに残りの日数を出す
on('ui.render', { component: 'SidebarTask' }, ($, e, next) => {
  const days = daysLeft(e.task)
  return tone(days) ? next({ ...e, suffix: label(days) }) : next(e)
})

$.ui.pane({ id: 'agenda', title: '期日', icon: 'calendar', place: 'home' })
on('ui.render', { component: 'Pane', id: 'agenda' }, $ => {
  const tasks = $.data.tasks.filter(task => daysLeft(task) !== null).sort((a, b) => String(a.due).localeCompare(String(b.due)))
  if (tasks.length === 0) return Text({ color: 'secondary' }, '期日のあるタスクはありません')
  return Column({ gap: 'inline', maxWidth: 760 }, tasks.map(task => {
    const days = daysLeft(task)
    return Row({ key: task.id, gap: 'block', padding: { x: 'block', y: 'row' }, radius: 8, background: 'fill', width: 'fill', align: 'baseline', onPress: () => $.app.open(task) },
      Text({ width: 72, digits: true, color: tone(days) ?? 'secondary' }, label(days)),
      Text({ lines: 1 }, `#${task.number} ${task.title}`),
      Spacer(),
      Text({ size: 'caption', color: 'secondary', lines: 1 }, `${task.boardName}・${task.columnLabel}`))
  }))
})
