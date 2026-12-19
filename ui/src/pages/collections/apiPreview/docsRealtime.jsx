import CodeBlock from '../../../components/CodeBlock.jsx'
import { ApiAlert, CodeTabs, SdkDocsLink, SectionTitle } from './components.jsx'
import { DOC_LINKS, getApiExampleURL, getDummyRecord } from './docsUtils.js'

export default function DocsRealtime({ collection }) {
  const baseURL = getApiExampleURL()
  const name = collection.name

  const eventData = JSON.stringify(
    {
      action: 'create',
      record: getDummyRecord(collection),
    },
    null,
    2,
  ).replace('"action": "create",', '"action": "create", // create, update or delete')

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        // (optionally) authenticate
        await pb.collection('users').authWithPassword('test@example.com', '123456');

        // subscribe to changes in any ${name} record
        pb.collection('${name}').subscribe('*', function (e) {
            console.log(e.action);
            console.log(e.record);
        }, { /* other options like: filter, expand, custom headers, etc. */ });

        // subscribe to changes only in the specified record
        pb.collection('${name}').subscribe('RECORD_ID', function (e) {
            console.log(e.action);
            console.log(e.record);
        }, { /* other options like: filter, expand, custom headers, etc. */ });

        ...

        // unsubscribe - remove all 'RECORD_ID' subscriptions
        pb.collection('${name}').unsubscribe('RECORD_ID');

        // unsubscribe - remove all '*' topic subscriptions
        pb.collection('${name}').unsubscribe('*');

        // unsubscribe - remove all collection subscriptions
        pb.collection('${name}').unsubscribe();
      `,
      footnote: <SdkDocsLink sdk="js" />,
    },
    {
      title: 'Dart SDK',
      language: 'dart',
      value: `
        import 'package:pocketbase/pocketbase.dart';

        final pb = PocketBase('${baseURL}');

        ...

        // (optionally) authenticate
        await pb.collection('users').authWithPassword('test@example.com', '123456');

        // subscribe to changes in any ${name} record
        pb.collection('${name}').subscribe('*', (e) {
            print(e.action);
            print(e.record);
        }, /* other options like: filter, expand, custom headers, etc. */);

        // subscribe to changes only in the specified record
        pb.collection('${name}').subscribe('RECORD_ID', (e) {
            print(e.action);
            print(e.record);
        }, /* other options like: filter, expand, custom headers, etc. */);

        ...

        // unsubscribe - remove all 'RECORD_ID' subscriptions
        pb.collection('${name}').unsubscribe('RECORD_ID');

        // unsubscribe - remove all '*' topic subscriptions
        pb.collection('${name}').unsubscribe('*');

        // unsubscribe - remove all collection subscriptions
        pb.collection('${name}').unsubscribe();
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        # init an SSE connection and start listening for messages
        # (the first message is always PB_CONNECT with the connection "clientId")
        curl -N '${baseURL}/api/realtime'

        # open a new terminal and submit the subscription topic(s)
        # with the "clientId" from the initial PB_CONNECT message
        curl -X POST \\
          -H 'Authorization:TOKEN' \\
          -H 'Content-Type:application/json' \\
          -d '{ "clientId": "YOUR_CLIENT_ID", "subscriptions": ["${name}/*"] }' \\
          '${baseURL}/api/realtime'

        # create/update/delete a record in the ${name} collection and
        # you should see the event message(s) in the first terminal
        # (as long as your client satisfies the topic API rule)
      `,
    },
  ]

  return (
    <div>
      <p>Subscribe to realtime changes via Server-Sent Events (SSE).</p>
      <p>
        Events are sent for <strong>create</strong>, <strong>update</strong> and{' '}
        <strong>delete</strong> record operations (see &quot;Event data format&quot; below).
      </p>
      <div className="alert alert-info">
        <p className="fw-bold">You could subscribe to a single record or to an entire collection.</p>
        <p>
          When you subscribe to a <strong>single record</strong>, the collection&apos;s{' '}
          <strong>View rule</strong> will be used to determine whether the subscriber is allowed to
          receive the event message.
        </p>
        <p className="mb-0">
          When you subscribe to an <strong>entire collection</strong>, the collection&apos;s{' '}
          <strong>List/Search rule</strong> will be used to determine whether the subscriber is
          allowed to receive the event message.
        </p>
      </div>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="GET/POST"
        path="/api/realtime"
        extra={
          <a href={DOC_LINKS.realtime} target="_blank" rel="noopener noreferrer">
            Realtime docs
          </a>
        }
      />
      <SectionTitle>Event data format</SectionTitle>
      <CodeBlock code={eventData} />
    </div>
  )
}
