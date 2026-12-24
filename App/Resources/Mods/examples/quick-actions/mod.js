const later = days => {
  const date = new Date($.clock.now() + days * 86400000)
  return [date.getFullYear(), date.getMonth() + 1, date.getDate()].map(part => String(part).padStart(2, '0')).join('-')
}

$.command.register({ id: 'tomorrow', title: '期日を明日にする', icon: 'calendar.badge.plus', places: ['task', 'palette'], shortcut: 'ctrl+cmd+d' })
$.command.register({ id: 'nextWeek', title: '期日を1週間後にする', icon: 'calendar', places: ['task', 'palette'] })
$.command.register({ id: 'copyLinks', title: 'リンクをまとめてコピー', icon: 'doc.on.doc', places: ['task', 'palette'] })

const withTask = run => ($, e) => (e.task ? run($, e.task) : $.ui.toast('先にタスクを選んでください'))
on('command.run', { id: 'tomorrow' }, withTask(($, task) => $.tasks.update(task, { due: later(1) })))
on('command.run', { id: 'nextWeek' }, withTask(($, task) => $.tasks.update(task, { due: later(7) })))
on('command.run', { id: 'copyLinks' }, withTask(($, task) => {
  $.app.copy([`#${task.number} ${task.title}`, ...task.links.map(link => link.url)].join('\n'))
  $.ui.toast('コピーしました')
}))
