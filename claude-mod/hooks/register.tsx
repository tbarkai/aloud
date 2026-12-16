import type { Register } from 'claude-code'

export const register: Register = on => {
  on('ui.render', { component: 'ContextMenu' }, ($, e, next) => {
    const selected = e.props.selection?.text

    if (selected === undefined || selected.trim() === '') {
      return next(e)
    }

    const { Box, Button } = $.ui.resolve(e)

    // Aloud takes the text and where to read it in an aloud:// link. `-g`
    // keeps Claude in front: Aloud brings its reader forward itself when the
    // link asks for one.
    const read = async (reader: 'shown' | 'hidden') => {
      const link = `aloud://read?reader=${reader}&text=${encodeURIComponent(selected)}`
      const { exitCode } = await $.process.run(['open', '-g', link])

      if (exitCode !== 0) {
        $.ui.toast("Couldn't open Aloud. Is it installed?")
      }
    }

    return (
      <Box flexDirection="column">
        <Button key="read-in-aloud" onPress={() => read('shown')}>
          Read in Aloud
        </Button>
        <Button key="read-in-aloud-background" onPress={() => read('hidden')}>
          Read in Aloud in Background
        </Button>
      </Box>
    )
  })
}
