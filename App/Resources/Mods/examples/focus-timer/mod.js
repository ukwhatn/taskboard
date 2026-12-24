const minutes = () => ({ work: Number($.options.work) || 25, rest: Number($.options.rest) || 5 })
const start = kind => $.store.set('timer', { kind, until: $.clock.now() + minutes()[kind] * 60000 })

// 1 秒ごとに見て、終わったら知らせる。時計の関数が動くたびに、出ている画面は描き直される
$.clock.every(1000, () => {
  const timer = $.store.get('timer')
  if (!timer || $.clock.now() < timer.until) return
  $.store.delete('timer')
  $.ui.sound('Glass')
  $.ui.notify({ title: timer.kind === 'work' ? '作業の時間が終わりました' : '休憩が終わりました' })
})

on('ui.render', { component: 'SidebarBottom' }, ($, e, next) => {
  const timer = $.store.get('timer')
  const left = timer ? Math.max(0, Math.ceil((timer.until - $.clock.now()) / 1000)) : 0
  return Column(next(e),
    Card(
      timer
        ? Row(
            Icon({ name: timer.kind === 'work' ? 'brain.head.profile' : 'cup.and.saucer', color: 'accent' }),
            Text({ digits: true, weight: 'semibold' }, `${Math.floor(left / 60)}:${String(left % 60).padStart(2, '0')}`),
            Spacer(),
            Button({ title: '終了', style: 'link', onPress: () => $.store.delete('timer') }))
        : Row(
            Button({ title: `作業 ${minutes().work}分`, onPress: () => start('work') }),
            Button({ title: `休憩 ${minutes().rest}分`, onPress: () => start('rest') }))))
})
