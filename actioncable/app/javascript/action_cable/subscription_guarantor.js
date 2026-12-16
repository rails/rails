import logger from "./logger"

// Responsible for ensuring channel subscribe command is confirmed, retrying until confirmation is received.
// Internal class, not intended for direct user manipulation.

class SubscriptionGuarantor {
  constructor(consumer) {
    this.consumer = consumer
    this.pendingIdentifiers = new Set()
  }

  guarantee(identifier) {
    if (this.pendingIdentifiers.has(identifier)) return

    logger.log(`SubscriptionGuarantor guaranteeing ${identifier}`)
    this.pendingIdentifiers.add(identifier)
    this.startGuaranteeing()
  }

  forget(identifier) {
    logger.log(`SubscriptionGuarantor forgetting ${identifier}`)
    this.pendingIdentifiers.delete(identifier)
    if (this.pendingIdentifiers.size === 0) this.stopGuaranteeing()
  }

  reset() {
    this.stopGuaranteeing()
    this.pendingIdentifiers.clear()
  }

  startGuaranteeing() {
    this.stopGuaranteeing()
    this.retryTimer = setInterval(() => {
      this.pendingIdentifiers.forEach((identifier) => {
        logger.log(`SubscriptionGuarantor resubscribing ${identifier}`)
        this.consumer.send({ command: "subscribe", identifier })
      })
    }, 500)
  }

  stopGuaranteeing() {
    clearInterval(this.retryTimer)
  }
}

export default SubscriptionGuarantor
