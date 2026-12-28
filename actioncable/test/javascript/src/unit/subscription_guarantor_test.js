import * as ActionCable from "../../../../app/javascript/action_cable/index"

const {module, test} = QUnit

module("ActionCable.SubscriptionGuarantor", hooks => {
  let guarantor
  hooks.beforeEach(() => guarantor = new ActionCable.SubscriptionGuarantor({}))
  hooks.afterEach(() => guarantor.reset())

  module("#guarantee", () => {
    test("guarantees an identifier only once", assert => {
      const identifier = JSON.stringify({ channel: "notifications" })

      assert.equal(guarantor.pendingIdentifiers.size, 0)
      guarantor.guarantee(identifier)
      assert.equal(guarantor.pendingIdentifiers.size, 1)
      guarantor.guarantee(identifier)
      assert.equal(guarantor.pendingIdentifiers.size, 1)
    })
  }),

  module("#forget", () => {
    test("removes an identifier", assert => {
      const identifier = JSON.stringify({ channel: "notifications" })

      assert.equal(guarantor.pendingIdentifiers.size, 0)
      guarantor.guarantee(identifier)
      assert.equal(guarantor.pendingIdentifiers.size, 1)
      guarantor.forget(identifier)
      assert.equal(guarantor.pendingIdentifiers.size, 0)
    })
  })
})
