# quoteguard-agentforce

An Agentforce employee agent on Salesforce DX that helps sales reps request quote discounts. Apex decides, the agent only talks.

## Overview

The rep asks for a discount. One Apex action checks credit in the ERP, applies the discount to the quote lines or sends the quote for approval, and writes an audit row. Approval lives on the Quote (`Approval_Status__c`, `Approver__c`).

## Architecture

See [docs/quote-approval-handover.md](docs/quote-approval-handover.md) for the current design, the limits and the demo script. The article in [docs/index.html](docs/index.html) explains the idea.

## Setup

`sf org login web -a kestrel`, then `sf project deploy start -o kestrel`. Assign the `QG_Sales_Rep` permission set and the agent permission set to the rep.

## Testing

`sf apex run test -o kestrel -w 10`

## Demo

Follow the demo script in the handover document.
